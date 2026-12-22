# docker-engine-legacy

The hand-written `Docker.Client` API of the
[`docker`](https://hackage.haskell.org/package/docker) package
([docker-hs](https://github.com/denibertovic/docker-hs)), kept for code
that uses it. It builds with GHC 9.6 to 9.10 and speaks Docker Engine API
v1.44, which current Docker accepts; otherwise it is unchanged.

New code should use [docker-engine](https://hackage.haskell.org/package/docker-engine),
which covers the whole API, generated from Docker's own definition.

## Usage

```haskell
import Control.Monad.IO.Class (liftIO)
import Docker.Client

main :: IO ()
main = do
  h <- defaultHttpHandler
  runDockerT (defaultClientOpts, h) $ do
    v <- getDockerVersion
    liftIO (print v)
```

`unixHttpHandler` connects to a unix socket other than the default one.

## License

BSD-3-Clause
([LICENSE](https://github.com/Ikepeeee/docker-engine/blob/master/legacy/LICENSE)).
