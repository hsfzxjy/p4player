# Called just inside flutter_inappwebview_windows' project() scope. Keep its
# pinned package names and versions, but avoid running NuGet on every build.
find_program(NUGET nuget)
if(NUGET)
  set(NUGET
    "${CMAKE_COMMAND}"
    "-DP4_NUGET=${NUGET}"
    "-P" "${CMAKE_CURRENT_LIST_DIR}/restore_webview_nuget.cmake"
    "--")
endif()
