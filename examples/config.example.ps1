# Copy locally to config.local.ps1, edit the placeholders, then dot-source it.
$env:DATINGPRO_ADB = 'C:\path\to\adb.exe'
$env:DATINGPRO_DEVICE = 'YOUR_AUTHORIZED_DEVICE_SERIAL'
# Defaults: supervised session. To use automatic mode, explicitly set opt-in and age bounds.
$env:DATINGPRO_ENABLE_AUTOMATIC = '0'
$env:DATINGPRO_MIN_AGE = ''
$env:DATINGPRO_MAX_AGE = ''
$env:DATINGPRO_REQUIRE_MONOGAMY = '0'
