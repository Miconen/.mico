# Run elevated by `mico windows`: copies the staged policies.json into
# Firefox's install folder, which only an admin can write.
param([Parameter(Mandatory)][string]$Source)
$dest = Join-Path $env:ProgramFiles 'Mozilla Firefox\distribution'
New-Item -ItemType Directory -Force $dest | Out-Null
Copy-Item -Force $Source (Join-Path $dest 'policies.json')
