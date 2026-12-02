#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
#
# Sourced by the scripts here, with $repo set to the repository's top: the
# .NET SDK in build/hostlauncher-win/dotnet, fetched by Microsoft's
# dotnet-install.sh when it is not there, and every cache it keeps under
# build/hostlauncher-win rather than the home folder.
#
#   . host/launcher-windows/Scripts/env.sh      (with repo=$PWD) for dotnet by hand

win="$repo/build/hostlauncher-win"
export DOTNET_ROOT="$win/dotnet"
export PATH="$DOTNET_ROOT:$PATH"
export DOTNET_CLI_TELEMETRY_OPTOUT=1
export DOTNET_NOLOGO=1
export DOTNET_SKIP_FIRST_TIME_EXPERIENCE=1
export DOTNET_CLI_HOME="$win/home"
export NUGET_PACKAGES="$win/nuget"
export NUGET_HTTP_CACHE_PATH="$win/nuget-http"
export NUGET_PLUGINS_CACHE_PATH="$win/nuget-plugins"
export MSBUILDDISABLENODEREUSE=1

if [ ! -x "$DOTNET_ROOT/dotnet" ]; then
    mkdir -p "$win/installer"
    curl -fsSL -o "$win/installer/dotnet-install.sh" https://dot.net/v1/dotnet-install.sh
    bash "$win/installer/dotnet-install.sh" --channel 8.0 --install-dir "$DOTNET_ROOT"
fi
