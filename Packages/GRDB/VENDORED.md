# Vendored GRDB.swift

- Upstream: https://github.com/groue/GRDB.swift
- Tag: v7.12.1
- Commit: ba709ef3c4976c5bde0eea7e997d6a7e31ac1c8d
- License: MIT (see LICENSE)
- Modification: Package.swift rewritten to link SQLCipher instead of the system SQLite, following
  the "GRDB+SQLCipher" instructions in upstream's Package.swift. Upstream tests, docs and Xcode projects
  are not included. GRDB sources are unmodified.

Regenerate with `Scripts/vendor-grdb.sh <tag>`. Do not edit files here by hand.
