#!/bin/bash
# Kept for older notes. The Flutter toolchain now lives in /var/tmp/flutter-env.
# This script just runs tools/setup-flutter.sh.
exec bash "$(dirname "$0")/setup-flutter.sh"
