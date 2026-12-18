"""Resolve request/response JSON Schemas from the tracked OpenAPI files."""
from pathlib import Path

import yaml
from jsonschema import Draft202012Validator, FormatChecker, RefResolver


class Contract:
    BASE = "https://p4player.test.invalid/"

    def __init__(self) -> None:
        root = Path(__file__).resolve().parents[3] / "docs/api"
        files = ("client-v1.yaml", "peer-v1.yaml", "common.yaml")
        self.docs = {name: yaml.safe_load((root / name).read_bytes()) for name in files}
        self.store = {self.BASE + name: doc for name, doc in self.docs.items()}
        self.formats = FormatChecker()
        self.validators = {}

    def resolver(self, name: str):
        return RefResolver(self.BASE + name, self.docs[name], store=self.store)

    def operation(self, route: str):
        name = "peer-v1.yaml" if route.startswith("/federation/v1/") else "client-v1.yaml"
        return name, self.docs[name]["paths"][route]["post"]

    def validate(self, route: str, status: int | None, media: str, value: dict) -> None:
        key = (route, status, media)
        if key not in self.validators:
            name, op = self.operation(route)
            if status is None:
                desc = op["requestBody"]
            else:
                responses = op["responses"]
                desc = responses.get(str(status), responses["default"])
            if "$ref" in desc:
                _, desc = self.resolver(name).resolve(desc["$ref"])
            if media not in desc["content"]:
                raise AssertionError(f"{route} ({status}): undeclared content type {media!r}")
            schema = desc["content"][media]["schema"]
            self.validators[key] = Draft202012Validator(
                {"$id": self.BASE + name, **self.docs[name], **schema},
                resolver=self.resolver(name), format_checker=self.formats,
            )
        issue = next(self.validators[key].iter_errors(value), None)
        if issue is not None:
            where = ".".join(str(part) for part in issue.absolute_path) or "<root>"
            raise AssertionError(f"{route} ({status}): OpenAPI validation failed at {where}: {issue.validator}")

    def check_shape_examples(self) -> int:
        count = 0
        for name in ("client-v1.yaml", "peer-v1.yaml"):
            doc = self.docs[name]
            for route, item in doc["paths"].items():
                op = item["post"]
                for status, slot in [(None, op["requestBody"]), (200, op["responses"]["200"])]:
                    for media, desc in slot["content"].items():
                        if "example" in desc:
                            self.validate(route, status, media, desc["example"])
                            count += 1
        return count
