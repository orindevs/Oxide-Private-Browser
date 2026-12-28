# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at http://mozilla.org/MPL/2.0/.

# Oxide NSIS branding defines. BrandShortName comes from defines.nsi
# (MOZ_APP_DISPLAYNAME=Oxide); do not redefine it here.
# The official release build branding.nsi is located in other-license/branding/firefox/
# The nightly build branding.nsi is located in browser/installer/windows/nsis/

# BrandFullNameInternal is used for some registry and file system values
# instead of BrandFullName and typically should not be modified.
!define BrandFullNameInternal "Oxide"
!define BrandFullName         "Oxide Browser"
!define CompanyName           "Orin Developers"
!define URLInfoAbout          "https://github.com/orindevs/Oxide-Private-Browser"
!define HelpLink              "https://github.com/orindevs/Oxide-Private-Browser/issues"

!define URLStubDownloadX86 "https://github.com/orindevs/Oxide-Private-Browser/releases"
!define URLStubDownloadAMD64 "https://github.com/orindevs/Oxide-Private-Browser/releases"
!define URLStubDownloadAArch64 "https://github.com/orindevs/Oxide-Private-Browser/releases"
!define URLManualDownload "https://github.com/orindevs/Oxide-Private-Browser/releases"
!define URLSystemRequirements "https://github.com/orindevs/Oxide-Private-Browser"
!define Channel "beta"

# NO uninstall survey (Qasim PC defect 21): the stock Firefox
# uninstaller opens ${URLUninstallSurvey} (a Mozilla qsurvey page)
# after uninstall. Empty here + patch-installer.py comments out
# every survey call in the ESR NSIS tree, so nothing opens and no
# Mozilla page is ever shown. Do not point this at Oxide either:
# uninstalling must not open a browser window.
!define URLUninstallSurvey ""

# UNSIGNED installer (0.1.0 Beta): SmartScreen will say
# "Unknown publisher" — that is honest, do not fake a cert name.
# CompanyName above is the version-resource publisher only.
!define CertNameDownload   ""
!define CertIssuerDownload ""

# Dialog units are used so the UI displays correctly with the system's DPI
# settings.
!define PROFILE_CLEANUP_LABEL_TOP "35u"
!define PROFILE_CLEANUP_LABEL_LEFT "0"
!define PROFILE_CLEANUP_LABEL_WIDTH "100%"
!define PROFILE_CLEANUP_LABEL_HEIGHT "80u"
!define PROFILE_CLEANUP_LABEL_ALIGN "center"
!define PROFILE_CLEANUP_CHECKBOX_LEFT "center"
!define PROFILE_CLEANUP_CHECKBOX_WIDTH "100%"
!define PROFILE_CLEANUP_BUTTON_LEFT "center"
!define INSTALL_BLURB_TOP "137u"
!define INSTALL_BLURB_WIDTH "60u"
!define INSTALL_FOOTER_TOP "-48u"
!define INSTALL_FOOTER_WIDTH "250u"
!define INSTALL_INSTALLING_TOP "70u"
!define INSTALL_INSTALLING_LEFT "0"
!define INSTALL_INSTALLING_WIDTH "100%"
!define INSTALL_PROGRESS_BAR_TOP "112u"
!define INSTALL_PROGRESS_BAR_LEFT "20%"
!define INSTALL_PROGRESS_BAR_WIDTH "60%"
!define INSTALL_PROGRESS_BAR_HEIGHT "12u"

!define PROFILE_CLEANUP_CHECKBOX_TOP_MARGIN "20u"
!define PROFILE_CLEANUP_BUTTON_TOP_MARGIN "20u"
!define PROFILE_CLEANUP_BUTTON_X_PADDING "40u"
!define PROFILE_CLEANUP_BUTTON_Y_PADDING "4u"

# Font settings that can be customized for each channel
!define INSTALL_HEADER_FONT_SIZE 28
!define INSTALL_HEADER_FONT_WEIGHT 400
!define INSTALL_INSTALLING_FONT_SIZE 28
!define INSTALL_INSTALLING_FONT_WEIGHT 400

# UI Colors that can be customized for each channel.
# Obsidian #121214 background, white text, ember #FF6B2B progress.
# NOTE: these colour the NSIS setup window only. The outer 7-Zip SFX
# extracting window is the prebuilt 7zSD stub (other-licenses/7zstub)
# and cannot be recoloured from here; it is suppressed via
# GUIMode="2" in app.tag and its icon/version resources are replaced
# post-package (build/windows/installer/oxide-installer-patch.py +
# build/windows/pullback-0.1.0-beta/fixver.py). Wizard artwork:
# wizHeader.bmp / wizHeaderRTL.bmp (150x57) + wizWatermark.bmp
# (164x314) in this directory, 24-bit BMP, Oxide two-arc logo on
# obsidian -- without them the unofficial-branding seed artwork
# staged by apply-branding.sh leaks into the wizard.
!define COMMON_TEXT_COLOR 0xFFFFFF
!define COMMON_BACKGROUND_COLOR 0x121214
!define INSTALL_INSTALLING_TEXT_COLOR 0xFFFFFF
# This color is written as 0x00BBGGRR because it's actually a COLORREF
# value: ember #FF6B2B -> 0x002B6BFF.
!define PROGRESS_BAR_BACKGROUND_COLOR 0x002B6BFF
