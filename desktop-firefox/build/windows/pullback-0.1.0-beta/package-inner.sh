#!/bin/bash
cd /c/oxide/src
./mach package > /c/oxide/package.log 2>&1
echo $? > /c/oxide/package.exit
