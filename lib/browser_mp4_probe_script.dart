const browserMp4ProbeScript = r'''
  // An isolated MSE initialization or media segment is not a standalone file.
  // Read only a prefix and require file metadata and a following media box.
  const standaloneMp4Prefix = (bytes, total) => {
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    let brand = false, metadata = false, fragmented = false;
    for (let offset = 0; offset + 8 <= bytes.length;) {
      const type = String.fromCharCode(...bytes.subarray(offset + 4, offset + 8));
      let size = view.getUint32(offset), header = 8;
      if (size === 1) {
        if (offset + 16 > bytes.length) return false;
        size = Number(view.getBigUint64(offset + 8));
        header = 16;
      }
      if (!Number.isSafeInteger(size) || size <= header || offset + size > total) return false;
      if (type === 'mdat') return brand && metadata ? (fragmented ? 'fmp4' : 'mp4') : null;
      if (offset + size > bytes.length) return false;
      if (type === 'ftyp') brand = true;
      if (type === 'pssh') return false;
      if (type === 'moof') fragmented = true;
      if (type === 'moov') {
        // Reject recognizable encrypted sample entries or protection boxes.
        for (let i = offset + header + 4; i + 4 <= offset + size; i++) {
          const tag = view.getUint32(i);
          if ([0x70737368, 0x656e6376, 0x656e6361].includes(tag)) {
            const box = view.getUint32(i - 4);
            if (box >= 8 && i - 4 + box <= offset + size) return false;
          }
        }
        metadata = true;
      }
      offset += size;
    }
    return false;
  };

  const publicStandaloneMp4 = async (url) => {
    const limit = 64 * 1024;
    const response = await fetch(url, {
      credentials: 'omit', headers: {Range: 'bytes=0-' + (limit - 1)},
      signal: AbortSignal.timeout(3500),
    });
    if (!response.body) return false;
    const reader = response.body.getReader();
    try {
      const range = /^bytes 0-(\d+)\/(\d+)$/i.exec(response.headers.get('Content-Range') || '');
      // A server can ignore Range. Do not fetch the complete asset in that case.
      if (response.status !== 206 || !range ||
          !/^video\/mp4(?:\s*;|$)/i.test(response.headers.get('Content-Type') || '')) return false;
      const length = Number(range[1]) + 1, total = Number(range[2]);
      if (!Number.isSafeInteger(total) || length > limit || length > total) return false;
      const prefix = new Uint8Array(length);
      let offset = 0;
      while (offset < length) {
        const {done, value} = await reader.read();
        if (done || value.length > length - offset) return false;
        prefix.set(value, offset);
        offset += value.length;
        const format = standaloneMp4Prefix(prefix.subarray(0, offset), total);
        if (format) return format;
      }
      return false;
    } finally {
      // Cancellation bounds our reads even if the server advertises the wrong range.
      reader.cancel().catch(() => {});
    }
  };

''';
