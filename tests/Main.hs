-- | The tests of docker-engine: those that need no daemon, and, with
-- @RUN_INTEGRATION_TESTS@ set, those against the daemon a @unix://@
-- @DOCKER_HOST@ names, else @/var/run/docker.sock@.
module Main (main) where

import           System.Environment (lookupEnv)
import           System.Process     (callProcess)
import           Test.Tasty

import qualified Docker.Engine      as Engine
import           Engine             (engineTests)
import           Fixtures           (fixtureTests)
import           Offline            (offlineTests)
import           Simple             (simpleTests)

main :: IO ()
main = do
  integration <- lookupEnv "RUN_INTEGRATION_TESTS"
  case integration of
    Nothing -> defaultMain (testGroup "Tests" [offlineTests, fixtureTests])
    Just _ -> do
      -- The image the tests run, which echoes $TEST.
      callProcess "docker" ["build", "-q", "-t", "docker-hs/test", "tests"]
      let client = dockerSocket >>= Engine.unixClient
      defaultMain (testGroup "Tests" [offlineTests, fixtureTests, engineTests client, simpleTests client])

-- | The socket named by a unix:// DOCKER_HOST, else the default one.
dockerSocket :: IO FilePath
dockerSocket = do
  host <- lookupEnv "DOCKER_HOST"
  pure $ case host of
    Just ('u' : 'n' : 'i' : 'x' : ':' : '/' : '/' : socket) -> socket
    _ -> Engine.defaultSocket
