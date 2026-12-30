# Security policy

## Reporting a vulnerability

Please do not describe a vulnerability in a public issue.

Use [Report a vulnerability](https://github.com/FirebirdSQL/firebird-docker/security/advisories/new) in the **Security** tab of this repository. If that page is not available, open an issue asking for a private contact, without any details.

This policy covers the Docker images: `Dockerfile`, entrypoint, and build and publish workflows. For Firebird itself, use the [Firebird repository](https://github.com/FirebirdSQL/firebird).

## Supported images

Images are rebuilt weekly, with the current packages of their base distribution, for every tag listed in the [README](README.md). Tags that are not listed there (e.g. `*-bullseye`) no longer receive updates.
