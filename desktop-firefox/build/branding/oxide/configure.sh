# Oxide branding for Firefox ESR 153.9 source.
# Copied to browser/branding/oxide/configure.sh by ../apply-branding.sh
# (which first seeds that directory from browser/branding/unofficial, then
# overlays these files, so any asset not yet replaced keeps building).
MOZ_APP_DISPLAYNAME=Oxide
MOZ_MACBUNDLE_ID=com.oxide.orin
MOZ_DISTRIBUTION_ID=com.oxide.orin
# Vendor / basename / app-id live in browser/confvars.sh, not here;
# apply-branding.sh patches them there (MOZ_APP_VENDOR=Orin,
# MOZ_APP_BASENAME=Oxide, MOZ_APP_ID={2eab4f4e-9cef-49b1-a8b8-fa61abeffa93}).
# That app-id is Oxide's permanent identity once shipped: never change it,
# or existing profiles/extensions will be treated as a different app.
