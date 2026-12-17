# A Windows remote host in a container: Server Core with agterm-server for Windows unpacked where its installer expects
# it. The installer itself runs on the first box-up, since it waits for the server to answer and a build step has
# nothing to keep it running.
ARG BASE=mcr.microsoft.com/windows/servercore:ltsc2025
FROM ${BASE}
ARG VERSION=0.47.1
ARG ARCH=x86_64
SHELL ["powershell", "-NoProfile", "-Command", "$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue';"]
RUN $zip = \"agterm-server-$env:VERSION-agw-windows-$env:ARCH.zip\"; \
    Invoke-WebRequest \"https://github.com/andriyg76/agterm-win/releases/download/v$env:VERSION/$zip\" -OutFile $zip; \
    Expand-Archive $zip \"$env:USERPROFILE\.local\lib\agterm-server.new\"; \
    Remove-Item $zip
WORKDIR C:/work
# nothing runs as pid 1 but this wait: the server runs detached, started by box-up
CMD ["powershell", "-NoProfile", "-Command", "while ($true) { Start-Sleep 3600 }"]
