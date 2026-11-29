# docker-dovecot

Multi-stage Alpine-based Dovecot image with the `fts_xapian` plugin.

## Changelog

### 2026-11-29

- Updated both build and runtime stages from Alpine 3.22 to Alpine 3.24
  (currently resolving to Alpine 3.24.4).
- Rebuilt and verified against Dovecot 2.4.5 and the matching Alpine packages.
