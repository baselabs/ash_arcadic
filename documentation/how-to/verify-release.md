<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Verify release archives

Follow these steps to check that the archives you download for an
AshArcadic release match its published checksums and source commit.

1. Download the package and documentation archives and `SHA256SUMS` from
   the same [GitHub release](https://github.com/baselabs/ash_arcadic/releases).
2. Run `sha256sum --check SHA256SUMS` in the download directory.
3. Compare the package archive's SHA-256 with the checksum for the same
   release on [Hex](https://hex.pm/packages/ash_arcadic). Open
   `release.json` in the documentation archive and compare its commit
   with the release tag's commit.
