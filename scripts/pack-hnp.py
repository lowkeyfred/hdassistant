#!/usr/bin/env python3
"""Packs the hda command line tool as a public HNP and injects it into the unsigned HAP.

    python3 scripts/pack-hnp.py --hap <entry-default-unsigned.hap> --cli <hda-cli ELF>
                                --script scripts/hda --version 0.1.0

An .hnp is a zip whose first directory level (<name>_<version>/) is stripped on install; the
files keep their unix modes. Installing the HAP puts it under /data/service/hnp/hda.org/ and
links /data/service/hnp/bin/hda (on the terminal's PATH) to bin/hda. The HAP carries it as
hnp/arm64-v8a/hda.hnp, declared in module.json5 (hnpPackages). The HAP signer code-signs the
ELF inside, so the CLI binary in the hnp must not be self-signed.
"""
import argparse
import io
import json
import os
import shutil
import tempfile
import time
import zipfile

NAME = 'hda'
HNP_ENTRY = 'hnp/arm64-v8a/%s.hnp' % NAME


def add(zf, name, data, mode, compress=zipfile.ZIP_DEFLATED):
    info = zipfile.ZipInfo(name, date_time=time.localtime()[:6])
    info.create_system = 3  # unix: external_attr carries the file mode
    info.external_attr = mode << 16
    info.compress_type = compress if data else zipfile.ZIP_STORED
    zf.writestr(info, data)


def build_hnp(cli, script, version):
    root = '%s_%s/' % (NAME, version)
    config = {
        'type': 'hnp-config',
        'name': NAME,
        'version': version,
        'install': {
            'links': [{'source': 'bin/hda', 'target': 'hda'}]
        }
    }
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, 'w') as zf:
        add(zf, root, b'', 0o42771)
        add(zf, root + 'bin/', b'', 0o42771)
        add(zf, root + 'bin/hda', open(script, 'rb').read().replace(b'\r\n', b'\n'), 0o100755)
        add(zf, root + 'bin/hda-cli-aarch64', open(cli, 'rb').read(), 0o100755)
        add(zf, root + 'hnp.json', json.dumps(config, indent=2).encode(), 0o100644)
    return buf.getvalue()


def inject(hap, hnp):
    fd, tmp = tempfile.mkstemp(suffix='.hap', dir=os.path.dirname(os.path.abspath(hap)))
    os.close(fd)
    try:
        with zipfile.ZipFile(hap) as src, zipfile.ZipFile(tmp, 'w') as dst:
            for item in src.infolist():
                if item.filename.startswith('hnp/'):
                    continue  # replaced below
                dst.writestr(item, src.read(item.filename))
            add(dst, 'hnp/', b'', 0o40755)
            add(dst, 'hnp/arm64-v8a/', b'', 0o40755)
            add(dst, HNP_ENTRY, hnp, 0o100644)
        shutil.move(tmp, hap)
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--hap', required=True)
    parser.add_argument('--cli', required=True)
    parser.add_argument('--script', required=True)
    parser.add_argument('--version', required=True)
    args = parser.parse_args()
    with open(args.cli, 'rb') as f:
        if f.read(4) != b'\x7fELF':
            raise SystemExit('pack-hnp: %s is not an ELF' % args.cli)
    hnp = build_hnp(args.cli, args.script, args.version)
    inject(args.hap, hnp)
    print('pack-hnp: %s (%d bytes) -> %s' % (HNP_ENTRY, len(hnp), args.hap))


if __name__ == '__main__':
    main()
