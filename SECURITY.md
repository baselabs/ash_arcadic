<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Security policy

Use this page to report a security issue in AshArcadic privately.

## Report a vulnerability

Submit a [private GitHub vulnerability report](https://github.com/baselabs/ash_arcadic/security/advisories/new)
or email the maintainer listed on [Hex](https://hex.pm/packages/ash_arcadic).
Avoid posting suspected vulnerabilities in public issues. The project
aims to respond within a week.

## Scope

AshArcadic owns the data layer's tenant scoping, query construction, and
storage checks. The host application owns its authorization policies and
encryption. The client and its transport manage connection authentication
and TLS.

See [Multitenancy and sensitive data](documentation/topics/resources/multitenancy.md)
for the storage rules and tenant boundary. See
[Compatibility](documentation/topics/about-ash-arcadic/compatibility.md)
for dependency advisories and fixed versions.
