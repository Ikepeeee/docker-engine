# docker-engine

[![Hackage](https://img.shields.io/hackage/v/docker-engine.svg)](https://hackage.haskell.org/package/docker-engine)
[![Build](https://github.com/Ikepeeee/docker-engine/actions/workflows/build.yml/badge.svg)](https://github.com/Ikepeeee/docker-engine/actions/workflows/build.yml)
[![License](https://img.shields.io/badge/license-BSD--3--Clause%20AND%20Apache--2.0-blue.svg)](#license)

A Haskell client for the [Docker Engine API](https://docs.docker.com/reference/api/engine/),
over a unix socket or TCP. Every operation and type of the API is generated
from Docker's own Swagger definition, so the whole API is covered and the
names match Docker's documentation.

- Every operation of API v1.44 as a function, with typed parameters, bodies
  and answers.
- One exception type, `DockerError`, that names the request that failed.
- Streamed answers (logs, events, pull and build progress) read as they
  come, the connection closed when the callback returns.
- Built on http-client, with no streaming framework in the API.

## Installation

Add `docker-engine` to the `build-depends` of your package:

```cabal
build-depends: docker-engine
```

## Quick start

```haskell
{-# LANGUAGE OverloadedStrings #-}

import Docker.Engine

main :: IO ()
main = do
  client <- clientFromEnv -- DOCKER_HOST, else /var/run/docker.sock
  created <- containerCreate client
    mkContainerCreateRequest
      { containerCreateRequestImage = Just "alpine:3"
      , containerCreateRequestCmd = Just ["echo", "hello"]
      }
    mkContainerCreateParams
  let cid = containerCreateResponseId created
  containerStart client cid mkContainerStartParams
  _ <- containerWait client cid mkContainerWaitParams
  (out, err) <- containerLogs client cid
    mkContainerLogsParams {containerLogsParamsStdout = Just True, containerLogsParamsStderr = Just True}
    (readStdoutStderr False)
  print (out, err) -- ("hello\n","")
  containerDelete client cid mkContainerDeleteParams
```

`Docker.Engine` re-exports the whole API. The names are long and many, so
importing it qualified, as `D`, reads well.

### Common tasks

`Docker.Engine.Simple` does common tasks with the operations, choosing a
policy where they leave it open, so it is imported beside `Docker.Engine`:

```haskell
{-# LANGUAGE OverloadedStrings #-}

import qualified Docker.Engine as D
import qualified Docker.Engine.Simple as S

main :: IO ()
main = do
  c <- D.clientFromEnv
  S.ensureImage c "alpine:3"
  out <- S.runContainer c D.mkContainerCreateRequest
    { D.containerCreateRequestImage = Just "alpine:3"
    , D.containerCreateRequestCmd = Just ["sh", "-c", "echo hello; exit 3"]
    }
  print out -- Output {outputExitCode = 3, outputStdout = "hello\n", outputStderr = ""}
```

| | |
|---|---|
| `runContainer` | create, start, wait, read stdout and stderr, and always remove |
| `withContainer`, `withNetwork`, `withVolume` | create, and remove after the action, also if it throws |
| `execIn` | run a command in a running container: its output and exit code |
| `pullImage`, `ensureImage` | pull, throwing a failure the stream reports; pull only if missing |
| `buildImage` | build from a tar context (`tarArchive`), give the image id, throw a failed step |
| `copyTo`, `copyFrom` | copy files in or out, as paths and contents |
| `followEvents` | each event the filters match, as it comes |

## Usage

- An operation is a function named after its operation id (`containerCreate`
  for `ContainerCreate`). Its path parameters come first, then its body, then
  a record of its query and header parameters. Every operation takes that
  record, as `mkNetworkDeleteParams`, even one that has no fields yet, so
  that a parameter a later API adds is no breaking change.
- An id is typed by what it names: `ContainerId`, `ImageRef` (a name or an
  id), `NetworkId`, `VolumeName`, `ExecId`, and the swarm's. A string
  literal is one, as `containerInspect c "web" ...`, and the answers that
  carry one give it typed, as `containerCreateResponseId`. `...ToText`
  gives its text. The `Id` of an `IdResponse`, which several operations
  answer, is text: wrap it, as `ExecId (idResponseId r)`.
- A record's fields are prefixed with its name. A field the definition does
  not require is a `Maybe`, and `mk...` gives a record with only its required
  fields set, to fill in with record update syntax. Fields the daemon always
  sends are not `Maybe`, though the definition leaves them optional:
  `containerInspectResponseState`, `containerSummaryId`, `networkName` and
  the like. Terse query parameters have readable fields:
  `imageBuildParamsTag` (`t`), `containerStopParamsTimeout` (`t`),
  `containerDeleteParamsRemoveVolumes` (`v`).
- A JSON body is always given, as a record built with `mk...`. A body of
  bytes is too, but for `imageCreate`, which takes one only to import an
  image (`Nothing` to pull).
- A string enum has an `...Other Text` constructor for values a newer daemon
  sends, and `...ToText` and `...FromText` conversions. `==` compares the
  values' text, so `RestartPolicyNameOther "always" == RestartPolicyNameAlways`.
  Values the definition leaves as strings are enums where they have a fixed
  set: `containerSummaryState` is a `ContainerStateStatus`, and
  `containerWaitParamsCondition` a `ContainerWaitCondition`.
- Every failure is a `DockerError` that names its request: an answer
  outside 2xx (and 304) with the daemon's message (`DockerStatusError`), an
  answer that does not decode, a connection that fails, or a client set up
  wrongly (a URL that does not parse; `clientFromEnv` refuses
  `DOCKER_TLS_VERIFY` rather than connect without TLS). An exception that a
  streaming callback throws itself passes through unchanged. A list the
  daemon answers as `null` is empty.
- An operation whose answer is in its headers returns them
  (`containerArchiveInfo`; `systemPing` returns its body and headers).
- An operation that streams its answer (logs, attach, pull, build, events,
  stats) hands it to a callback as a `StreamResponse`, whose `streamRead`
  gives the next chunk; `Docker.Engine.Stream` reads multiplexed
  output (`readFrames`, for a container without a TTY; use `readAll` for one
  with) and JSON progress lines (`readJsonLines`); see Streams below.
  A pull or build that fails may still answer 200: `eachProgress` throws
  its error.
- Parameters the API takes as JSON in a string are typed: `filters`
  (`Map Text [Text]`), a build's `buildargs`, `labels` and `cachefrom`, and
  registry credentials (`X-Registry-Auth` is an `AuthConfig`, sent as
  base64 JSON).
- A body of bytes, as a build context, is a `Body`: `bodyBytes`, `bodyFile`,
  `bodyStream` or `bodyChunked`. No http-client type is part of the API but
  the `Manager` that `clientWithManager` takes, for TLS.
- `containerAttach` and `execStart` only read the container's output; its
  input cannot be written.

### Which function does what

The functions are named after Docker's operation ids, which are not always
the names one looks for:

| To | Use |
|---|---|
| run a container | `containerCreate`, `containerStart`, `containerWait`, then `containerLogs` with `readStdoutStderr` |
| pull an image | `imageCreate` with `imageCreateParamsFromImage`, and `eachProgress` |
| build an image | `imageBuild` with a tar `Body`, and `eachProgress`; the image id is in the `BuildInfo` whose `buildInfoAux` is set |
| push an image | `imagePush` |
| run a command in a container | `containerExec` (creates the exec; its id is `ExecId (idResponseId r)`), `execStart` with `readStdoutStderr`, then `execInspect` for its exit code |
| follow logs or events | `containerLogs` with `containerLogsParamsFollow`, `systemEvents`, with `eachFrame` or `eachJsonLine` |
| copy files in or out | `putContainerArchive`, `containerArchive` (tar archives), `containerArchiveInfo` (a path's stat) |
| list by label | `containerList` and the like, with `...ParamsFilters = Just (Map.fromList [("label", ["k=v"])])` |
| networks and volumes | `networkCreate`, `networkConnect`, `networkDelete`; `volumeCreate`, `volumeDelete` |
| wait for a container to stop | `containerWait` with `containerWaitParamsCondition = Just ContainerWaitConditionNotRunning` |
| clean up what may be gone | `ignoreNotFound (containerDelete c cid ...)`; `orNotFound` to inspect |

### Streams

- A streaming operation's callback runs while the connection is open, and it
  closes when the callback returns or throws. To stop following logs or
  events, bound the call with `System.Timeout.timeout`, or kill its thread.
- `eachFrame`, `eachJsonLine` and `eachProgress` are callbacks to pass as
  they are; `forEach` and `foldStream` run over the readers `frames` and
  `jsonLines`.
- A container's or exec's output is multiplexed unless it has a TTY:
  `readOutput tty` reads either. The content type cannot tell which, since a
  non-TTY exec answers `raw-stream` though its output is multiplexed.
- Progress decodes as its record: `CreateImageInfo` for a pull,
  `BuildInfo` for a build, `PushImageInfo` for a push, or any `Value`.
  `eachProgress` throws a `DockerProgressError` at a message that reports an
  error, as a failed pull or build does though it answered 200.
- A build's `rm` does not remove the intermediate container of a failed
  step; `forcerm` does. The classic builder is what the API runs: BuildKit
  (`version=2`) needs a session this library does not provide.

### Errors

- `isNotFound` (404) and `isConflict` (409) test a `DockerError`;
  `dockerErrorMessage` gives the daemon's message. A 409 means more than
  one thing: a name in use, or a container that is not running (as of an
  exec).
- A 304 is no error: stopping a stopped container, or starting a started
  one, returns as if it did.

## Supported versions

| | |
|---|---|
| GHC | 9.6, 9.8 and 9.10, each tested in CI |
| Docker Engine API | v1.44, of Docker Engine 25 and later. `withApiVersion`, or `DOCKER_API_VERSION` for `clientFromEnv`, asks for another, whose answers may not match the types. |
| Platforms | Linux and macOS. Windows named pipes are not supported. |

`DOCKER_HOST` may name a `unix://` socket or a `tcp://` address. For TLS,
give a manager that has it to `clientWithManager`: `clientFromEnv` refuses
`DOCKER_TLS_VERIFY` rather than connect without TLS.

## Relation to the `docker` package

This is a maintained fork of [docker-hs](https://github.com/denibertovic/docker-hs)
(the `docker` package on Hackage), which has had no release since 2022 and
speaks an API version that current Docker rejects. `Docker.Engine` is new.
The fork's original hand-written API, `Docker.Client`, is the separate
[docker-engine-legacy](https://github.com/Ikepeeee/docker-engine/tree/master/legacy)
package, updated to build with current GHC and to speak API v1.44, for code
that uses it. The aim is to hand the work back as the `docker` package once
its maintenance can be taken over.

## Documentation

The API documentation is on
[Hackage](https://hackage.haskell.org/package/docker-engine), starting at
the `Docker.Engine` module. Changes are in the
[changelog](https://github.com/Ikepeeee/docker-engine/blob/master/CHANGELOG.md).

## Contributing

Issues and pull requests are welcome. See
[CONTRIBUTING.md](https://github.com/Ikepeeee/docker-engine/blob/master/CONTRIBUTING.md),
which also describes how to build, test and regenerate the library.

## License

The library is under the BSD-3-Clause license
([LICENSE](https://github.com/Ikepeeee/docker-engine/blob/master/LICENSE)).
The documentation in the generated modules comes from Moby's API
definition, under the Apache License 2.0
([spec/LICENSE](https://github.com/Ikepeeee/docker-engine/blob/master/spec/LICENSE),
[spec/NOTICE](https://github.com/Ikepeeee/docker-engine/blob/master/spec/NOTICE)),
so the package as a whole is `BSD-3-Clause AND Apache-2.0`.
