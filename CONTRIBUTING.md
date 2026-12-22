# Contributing

If you wish to contribute please see [any issue on GitHub tagged with "help
wanted"](https://github.com/Ikepeeee/docker-engine/issues?q=is%3Aopen+is%3Aissue+label%3A%22help+wanted%22).
Before starting to work, consider commenting on the issue you want to resolve or
open a new issue to discuss design decisions and implementation details. This is
so that no development cycles go to waste on implementing a feature that might
not get merged either because of implementation details or other reasons.

Make sure to submit your PR's against the `master` branch.

## Project setup

You need the [Haskell Tool Stack](https://docs.haskellstack.org/en/stable/install_and_upgrade/)
and `make`. Run `make help` to see the commands for building, testing and
releasing.

- `stack.yaml` builds three packages with GHC 9.10: the library (`.`), the
  code generator (`codegen/`), and docker-engine-legacy (`legacy/`), the
  original `Docker.Client` API, which only gets fixes. CI also builds with GHC 9.6 and 9.8 (`--resolver lts-22.44` and
  `--resolver lts-23.28`), with `-Werror`: keep the build free of warnings.

## Tests

- `make test` runs the tests that need no daemon.
- `make test-integration` also runs those against a running Docker. They use
  the socket a `unix://` `DOCKER_HOST` names, else `/var/run/docker.sock`,
  build a `docker-hs/test` image, and create and remove their own
  containers, images and networks.
- `tests/fixtures` holds a daemon's real answers, which `make test` decodes
  into the generated types. `scripts/capture-fixtures.sh` records them again
  from the daemon `DOCKER_HOST` names: it reads back only what it creates,
  and replaces the host name, home directory, user and daemon id. Read the
  diff before committing them.

## Generated code

`src/Docker/Engine/Types.hs` and `src/Docker/Engine/Operations.hs` are
generated from Docker's Swagger definition, `spec/v1.44.yaml`, by the
generator in `codegen/`. Do not edit them: change the generator or the spec,
then run `make generate`. CI fails if they differ from what the generator
writes. `Docker.Engine.Internal` is what the generated code calls; it is not
part of the stable API.
