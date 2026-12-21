# Security policy

## Supported versions

Security fixes go into the latest release of agterm-win and agterm-server for Windows, the newest `release/v*` line.
Older lines get no fixes; update to the latest release.

## Reporting a vulnerability

Report it privately through GitHub: **Security ▸ Report a vulnerability** on
[andriyg76/agterm-win](https://github.com/andriyg76/agterm-win/security/advisories/new).
Do not open a public issue for it.

Say what is affected (agterm-win, agterm-server, `agtermctl`, `agterm-sh`, an installer or package), the version, and
how to reproduce it. You get an answer within a week; a confirmed issue is fixed in a release and credited in its
advisory unless you ask otherwise.

A vulnerability in upstream agterm code that this fork shares (`agtermCore`, the control protocol) is reported here
too; it is forwarded to [umputun/agterm](https://github.com/umputun/agterm) when it applies there.
