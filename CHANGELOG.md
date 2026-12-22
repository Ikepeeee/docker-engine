# CHANGELOG

## 0.1.0.0 (unreleased)

First release. A client for the Docker Engine API v1.44, forked from the
`docker` package (docker-hs) 0.7.0.1, whose hand-written `Docker.Client` API
is now the separate docker-engine-legacy package.

- `Docker.Engine.Operations` and `Docker.Engine.Types`: every operation and
  type of the API, generated from Docker's Swagger definition (`spec/`) by
  `codegen`, with an overlay (`codegen/app/Overlay.hs`) for what the
  definition does not say:
  - ids typed by what they name (`ContainerId`, `ImageRef`, `NetworkId`,
    `VolumeName`, `ExecId`, and the swarm's);
  - a `...Params` record for every operation, so that a parameter a later
    API adds is no breaking change;
  - fields the daemon always sends are not `Maybe`;
  - enums for fixed sets of strings, with a constructor for values a newer
    daemon sends, compared by their text;
  - readable fields for terse query parameters, and typed JSON parameters
    (`filters`, `buildargs`, `labels`, registry credentials).
  - `Eq`, `Ord`, `Show`, `Generic` and `NFData` for every type, `Hashable`
    for ids and enums, and JSON written directly with `toEncoding`.
- `Docker.Engine.Client`: an abstract `Client` over a unix socket or HTTP,
  from `DOCKER_HOST` with `clientFromEnv`; every failure a `DockerError`
  that names its request, with `isNotFound`, `orNotFound` and the like.
- `Docker.Engine.Stream`: logs, events and progress read as they come:
  multiplexed output with or without a TTY, JSON lines, and progress whose
  in-stream failure is thrown.
- `Docker.Engine.Simple`: common tasks made of the operations, as
  `runContainer`, `execIn`, `ensureImage`, `buildImage`, `copyTo` and
  `copyFrom`, and `with...` functions that remove what they create.
- No http-client type in the API but the `Manager` of `clientWithManager`.
- GHC 9.6, 9.8 and 9.10, each tested in CI against Docker, without
  warnings.
- Answers recorded from Docker 29 (`tests/fixtures`), decoded into the
  generated types by the tests that need no daemon.
- Licensed `BSD-3-Clause AND Apache-2.0`, for the spec's documentation in
  the generated modules; Moby's `NOTICE` is included.
