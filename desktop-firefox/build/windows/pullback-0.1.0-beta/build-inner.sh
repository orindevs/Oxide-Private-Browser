#!/bin/bash
cd /c/oxide/src
./mach build -j10 > /c/oxide/build.log 2>&1
echo $? > /c/oxide/build.exit
