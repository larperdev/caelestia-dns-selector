#!/usr/bin/env python3
"""Apply the Caelestia DNS selector overlay to a Caelestia shell tree and manage its config."""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
import tempfile
from pathlib import Path

DEFAULT_STATUS_ICONS = [
    {"id": "lockStatus", "enabled": True},
    {"id": "audio", "enabled": False},
    {"id": "microphone", "enabled": False},
    {"id": "kbLayout", "enabled": False},
    {"id": "network", "enabled": True},
    {"id": "bluetooth", "enabled": True},
    {"id": "battery", "enabled": True},
]


def error(message: str) -> None:
    print(f"error: {message}", file=sys.stderr)
    raise SystemExit(1)


def indented(lines: list[str], prefix: str) -> str:
    return "".join(f"{prefix}{line}\n" if line else "\n" for line in lines)


def patch_status_icons(path: Path) -> None:
    text = path.read_text()
    if re.search(r'roleValue:\s*"dns"', text):
        error(f"{path}: upstream already defines a dns status icon; update the overlay manually")

    pattern = re.compile(
        r'(?m)^(?P<indent>[ \t]*)DelegateChoice[ \t]*\{\s*\n'
        r'(?P=indent)[ \t]+roleValue:[ \t]*"bluetooth"[^\n]*\n'
    )
    match = pattern.search(text)
    if not match:
        error(f"{path}: could not find the bluetooth status icon delegate anchor")

    snippet = indented(
        [
            "DelegateChoice {",
            '    roleValue: "dns"',
            "    delegate: EntryWrapper {",
            "        MaterialIcon {",
            "            animate: true",
            '            text: "dns"',
            "            color: root.colour",
            "        }",
            "    }",
            "}",
        ],
        match.group("indent"),
    )
    path.write_text(text[: match.start()] + snippet + text[match.start() :])


def patch_content_popout(path: Path) -> None:
    text = path.read_text()
    if re.search(r'name:\s*"dns"', text):
        error(f"{path}: upstream already defines a dns popout; update the overlay manually")

    pattern = re.compile(
        r'(?m)^(?P<indent>[ \t]*)Popout[ \t]*\{\s*\n'
        r'(?P=indent)[ \t]+name:[ \t]*"bluetooth"[^\n]*\n'
    )
    match = pattern.search(text)
    if not match:
        error(f"{path}: could not find the bluetooth popout anchor")

    snippet = indented(
        [
            "Popout {",
            '    name: "dns"',
            "    sourceComponent: Dns {",
            "        popouts: root.popouts",
            "    }",
            "}",
            "",
        ],
        match.group("indent"),
    )
    path.write_text(text[: match.start()] + snippet + text[match.start() :])


def patch_wrapper_focus(path: Path) -> None:
    old = 'when: root.isDetached || (root.hasCurrent && root.currentName === "wirelesspassword")'
    new = (
        'when: root.isDetached || '
        '(root.hasCurrent && ["wirelesspassword", "dns"].includes(root.currentName))'
    )

    text = path.read_text()
    if new in text:
        return
    if text.count(old) != 1:
        error(f"{path}: could not locate the popout keyboard-focus binding")
    path.write_text(text.replace(old, new))


def apply_tree(tree: Path, src: Path) -> None:
    if not (tree / "shell.qml").is_file():
        error(f"{tree}: not a Caelestia shell tree (shell.qml not found)")
    if not src.is_file():
        error(f"{src}: Dns.qml source file not found")

    status_icons = tree / "modules/bar/components/StatusIcons.qml"
    content = tree / "modules/bar/popouts/Content.qml"
    wrapper = tree / "modules/bar/popouts/Wrapper.qml"
    target = tree / "modules/bar/popouts/Dns.qml"
    for path in (status_icons, content, wrapper):
        if not path.is_file():
            error(f"{path}: expected upstream file is missing")

    patch_status_icons(status_icons)
    patch_content_popout(content)
    patch_wrapper_focus(wrapper)

    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(src.read_bytes())

    print(f"Patched {status_icons.relative_to(tree)}")
    print(f"Patched {content.relative_to(tree)}")
    print(f"Patched {wrapper.relative_to(tree)}")
    print(f"Added   {target.relative_to(tree)}")


def write_json(path: Path, data: object) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    mode = path.stat().st_mode & 0o777 if path.exists() else 0o644
    payload = json.dumps(data, indent=4, ensure_ascii=False) + "\n"

    fd, tmp_name = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.", text=True)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(payload)
        os.chmod(tmp_name, mode)
        os.replace(tmp_name, path)
    finally:
        if os.path.exists(tmp_name):
            os.unlink(tmp_name)


def read_config(path: Path) -> dict:
    if not path.exists():
        return {}
    raw = path.read_text()
    if not raw.strip():
        return {}
    try:
        data = json.loads(raw)
    except json.JSONDecodeError as exc:
        error(f"{path}: invalid JSON: {exc}")
    if not isinstance(data, dict):
        error(f"{path}: expected a JSON object at the top level")
    return data


def update_config(path: Path, remove_dns: bool = False) -> None:
    if remove_dns:
        if not path.exists():
            return
        data = read_config(path)
        bar = data.get("bar")
        if not isinstance(bar, dict):
            return
        icons = bar.get("statusIcons")
        if not isinstance(icons, list):
            return
        filtered = [
            item
            for item in icons
            if not (isinstance(item, dict) and item.get("id") == "dns")
        ]
        if filtered == icons:
            return
        if filtered == DEFAULT_STATUS_ICONS:
            bar.pop("statusIcons", None)
        else:
            bar["statusIcons"] = filtered
        write_json(path, data)
        print(f"Removed dns from statusIcons in {path}")
        return

    data = read_config(path)
    bar = data.get("bar")
    if bar is None:
        bar = {}
        data["bar"] = bar
    elif not isinstance(bar, dict):
        error(f"{path}: 'bar' must be a JSON object")

    icons = bar.get("statusIcons")
    if icons is None:
        icons = [dict(item) for item in DEFAULT_STATUS_ICONS]
        bar["statusIcons"] = icons
    elif not isinstance(icons, list):
        error(f"{path}: 'bar.statusIcons' must be a JSON array")

    dns_entry = next(
        (item for item in icons if isinstance(item, dict) and item.get("id") == "dns"),
        None,
    )
    if dns_entry is None:
        dns_entry = {"id": "dns", "enabled": True}
        ids = [item.get("id") if isinstance(item, dict) else None for item in icons]
        if "network" in ids:
            icons.insert(ids.index("network") + 1, dns_entry)
        elif "bluetooth" in ids:
            icons.insert(ids.index("bluetooth"), dns_entry)
        elif "battery" in ids:
            icons.insert(ids.index("battery"), dns_entry)
        else:
            icons.append(dns_entry)
        print(f"Added dns to statusIcons in {path}")
    elif dns_entry.get("enabled") is not True:
        dns_entry["enabled"] = True
        print(f"Enabled dns in statusIcons in {path}")
    else:
        print(f"DNS selector already present in {path}")

    write_json(path, data)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)

    tree_parser = subparsers.add_parser("tree", help="patch a clean Caelestia shell tree")
    tree_parser.add_argument("--tree", required=True, type=Path)
    tree_parser.add_argument("--src", required=True, type=Path)

    config_parser = subparsers.add_parser("config", help="update Caelestia shell.json")
    config_parser.add_argument("--file", required=True, type=Path)
    config_parser.add_argument("--remove-dns", action="store_true")

    args = parser.parse_args()
    if args.command == "tree":
        apply_tree(args.tree, args.src)
    else:
        update_config(args.file, args.remove_dns)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
