#!/usr/bin/env python3
"""把 .ips 崩溃报告里的异常、终止原因和主线程栈打出来（用于 CI 排查闪退）。"""
import json
import sys


def main(paths):
    for path in paths:
        print(f"==== {path}")
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as handle:
                lines = handle.read().splitlines()
            header = json.loads(lines[0])
            body = json.loads("\n".join(lines[1:]))
            print("app:", header.get("app_name"), header.get("bundleID"))
            print("exception:", body.get("exception"))
            print("termination:", body.get("termination"))
            print("asi:", body.get("asi"))
            images = body.get("usedImages", [])
            threads = body.get("threads", [])
            for thread in threads[:2]:
                print(f"-- thread {thread.get('name') or thread.get('id')} crashed={thread.get('crashed')}")
                for frame in thread.get("frames", [])[:16]:
                    index = frame.get("imageIndex", 0)
                    name = images[index].get("name") if index < len(images) else "?"
                    print("   ", name, frame.get("symbol"), frame.get("imageOffset"))
        except Exception as exc:  # noqa: BLE001
            print("parse failed:", exc)


if __name__ == "__main__":
    main(sys.argv[1:])
