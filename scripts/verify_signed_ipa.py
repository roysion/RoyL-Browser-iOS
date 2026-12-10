#!/usr/bin/env python3
"""校验已签名 IPA：bundle id / 描述文件 / CodeDirectory / entitlements / CodeResources。

用法:
    python3 scripts/verify_signed_ipa.py <signed.ipa> [profile.mobileprovision]

退出码 0 表示全部通过。
"""
import base64
import hashlib
import os
import plistlib
import struct
import subprocess
import sys
import tempfile
import zipfile

CD_HASH_TYPES = {1: "SHA-1", 2: "SHA-256"}


def blob_entries(blob):
    magic, _length, count = struct.unpack(">III", blob[:12])
    if magic != 0xFADE0CC0:
        raise SystemExit(f"SuperBlob magic 异常: 0x{magic:08x}")
    return {
        struct.unpack(">II", blob[12 + i * 8: 20 + i * 8])[0]:
        struct.unpack(">II", blob[12 + i * 8: 20 + i * 8])[1]
        for i in range(count)
    }


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2

    ipa = sys.argv[1]
    profile_path = sys.argv[2] if len(sys.argv) > 2 else None
    results = []

    def check(name, cond, extra=""):
        results.append(bool(cond))
        print(("PASS " if cond else "FAIL ") + name + (f" — {extra}" if extra else ""))

    with tempfile.TemporaryDirectory() as tmp:
        with zipfile.ZipFile(ipa) as z:
            z.extractall(tmp)

        payload = os.path.join(tmp, "Payload")
        apps = [d for d in os.listdir(payload) if d.endswith(".app")]
        if not apps:
            check("IPA 内有 .app", False)
            return 1
        app_dir = os.path.join(payload, apps[0])
        print(f"App bundle: {apps[0]}\n")

        info = plistlib.load(open(os.path.join(app_dir, "Info.plist"), "rb"))
        bundle_id = info.get("CFBundleIdentifier", "")
        print(f"bundle id : {bundle_id}")
        print(f"版本      : {info.get('CFBundleShortVersionString')} ({info.get('CFBundleVersion')})")
        print(f"最低系统  : {info.get('MinimumOSVersion')}\n")

        emb_path = os.path.join(app_dir, "embedded.mobileprovision")
        check("包含 embedded.mobileprovision", os.path.exists(emb_path))
        if not os.path.exists(emb_path):
            return 1

        if profile_path:
            check("embedded 描述文件与提供的文件一致",
                  open(emb_path, "rb").read() == open(profile_path, "rb").read())

        plist_tmp = os.path.join(tmp, "profile.plist")
        with open(plist_tmp, "wb") as fh:
            subprocess.run(
                ["openssl", "smime", "-inform", "der", "-verify", "-noverify",
                 "-in", emb_path, "-out", plist_tmp],
                check=True, capture_output=True,
            )
        profile = plistlib.load(open(plist_tmp, "rb"))
        app_id_ent = (profile.get("Entitlements") or {}).get("application-identifier", "")
        expected_bundle = app_id_ent.split(".", 1)[1] if "." in app_id_ent else app_id_ent
        check("bundle id 与描述文件 App ID 一致", bundle_id == expected_bundle,
              f"profile={expected_bundle}")
        print(f"设备 UDID : {profile.get('ProvisionedDevices')}")
        print(f"过期时间  : {profile.get('ExpirationDate')}")
        print(f"团队      : {profile.get('TeamIdentifier')} {profile.get('TeamName')}\n")

        exec_name = info.get("CFBundleExecutable", apps[0][:-4])
        exe = os.path.join(app_dir, exec_name)
        data = open(exe, "rb").read()
        magic = struct.unpack("<I", data[:4])[0]
        if magic != 0xFEEDFACF:
            check("可执行文件是 64 位 Mach-O", False)
            return 1
        _, _, _, ncmds, _, _, _ = struct.unpack("<iiIIIII", data[4:32])
        off, code_sig = 32, None
        while off < len(data):
            cmd, size = struct.unpack("<II", data[off:off + 8])
            if cmd == 0x1D:
                code_sig = struct.unpack("<II", data[off + 8:off + 16])
            off += size
            if size == 0:
                break
        check("存在 LC_CODE_SIGNATURE", code_sig is not None, code_sig)
        if not code_sig:
            return 1

        dataoff, datasize = code_sig
        blob = data[dataoff:dataoff + datasize]
        entries = blob_entries(blob)
        check("SuperBlob 含 CodeDirectory/CMS",
              all(k in entries for k in (0, 0x10000)),
              ", ".join(hex(k) for k in sorted(entries)))

        cd = entries[0]
        hdr = struct.unpack(">IIIIIIIIIBBBBI", blob[cd:cd + 44])
        check("CodeDirectory 版本 >= v2", hdr[2] >= 0x20000, hex(hdr[2]))
        print(f"hash 算法 : {CD_HASH_TYPES.get(hdr[10], hdr[10])}, code slots = {hdr[7]}\n")

        if 5 in entries:
            o = entries[5]
            _, length = struct.unpack(">II", blob[o:o + 8])
            ent = plistlib.loads(blob[o + 8:o + length])
            check("entitlements application-identifier 正确",
                  ent.get("application-identifier") == app_id_ent,
                  ent.get("application-identifier"))
            check("get-task-allow 为 false（非调试签名）", ent.get("get-task-allow") is False)

        cr_path = os.path.join(app_dir, "_CodeSignature", "CodeResources")
        check("存在 _CodeSignature/CodeResources", os.path.exists(cr_path))
        if os.path.exists(cr_path):
            cr = plistlib.load(open(cr_path, "rb"))
            bad = []
            for name in os.listdir(app_dir):
                full = os.path.join(app_dir, name)
                if not os.path.isfile(full):
                    continue
                item = (cr.get("files2") or {}).get(name) or (cr.get("files") or {}).get(name)
                if not item:
                    continue
                raw = open(full, "rb").read()
                if isinstance(item, dict):
                    if item.get("hash") and item["hash"] != hashlib.sha1(raw).digest():
                        bad.append(name + ":sha1")
                    if item.get("hash2") and item["hash2"] != hashlib.sha256(raw).digest():
                        bad.append(name + ":sha256")
                elif isinstance(item, bytes):
                    if item != hashlib.sha1(raw).digest():
                        bad.append(name + ":sha1")
            check("CodeResources 与文件哈希一致", not bad, bad)

    print()
    ok = all(results)
    print("RESULT:", "ALL CHECKS PASSED" if ok else "SOME CHECKS FAILED")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
