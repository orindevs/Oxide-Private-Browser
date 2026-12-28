#!/bin/bash
mkdir -p /c/oxide/final
cp /c/oxide/src/obj-oxide-windows/dist/oxide-153.9.0.en-US.win64.installer.exe /c/oxide/final/oxide-desktop-0.1.0-beta-win64.exe
cp /c/oxide/src/obj-oxide-windows/dist/oxide-153.9.0.en-US.win64.zip /c/oxide/final/oxide-desktop-0.1.0-beta-win64.zip
cd /c/oxide/final && sha256sum * && ls -lh
python3 - <<'PY'
import zipfile
z=zipfile.ZipFile("C:/oxide/final/oxide-desktop-0.1.0-beta-win64.zip")
cfg=z.read("oxide/oxide.cfg").decode()
print("template snippet in zip cfg:", "Profile template first-run install" in cfg)
print("files",len(z.namelist()))
PY
