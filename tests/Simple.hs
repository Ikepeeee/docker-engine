{-# LANGUAGE OverloadedStrings   #-}
{-# LANGUAGE ScopedTypeVariables #-}

-- | Integration tests of "Docker.Engine.Simple" against a running daemon.
module Simple (simpleTests) where

import           Control.Concurrent    (forkIO, killThread, newEmptyMVar,
                                        threadDelay, tryPutMVar, takeMVar)
import           Control.Exception     (bracket, try)
import           Control.Monad         (void, when)
import qualified Data.Map.Strict       as Map
import           Data.Text             (Text)
import           System.Timeout        (timeout)
import           Test.Tasty
import           Test.Tasty.HUnit

import           Docker.Engine
import qualified Docker.Engine.Simple  as S

-- | A container of the test image, labelled, running the command.
request :: [Text] -> ContainerCreateRequest
request cmd =
  mkContainerCreateRequest
    { containerCreateRequestImage = Just "docker-hs/test:latest"
    , containerCreateRequestCmd = Just cmd
    , containerCreateRequestLabels = Just (Map.fromList [("test", "docker-engine-simple")])
    }

simpleTests :: IO Client -> TestTree
simpleTests getClient =
  testGroup
    "Docker.Engine.Simple against the daemon"
    [ testCase "run a container to completion, and remove it" $ do
        c <- getClient
        out <- S.runContainer c (request ["sh", "-c", "echo out; echo err >&2; exit 3"])
        out @?= S.Output 3 "out\n" "err\n"
        left <- containerList c mkContainerListParams
          { containerListParamsAll = Just True
          , containerListParamsFilters = Just (Map.fromList [("label", ["test=docker-engine-simple"])])
          }
        map containerSummaryId left @?= []
    , testCase "a TTY's output is all stdout" $ do
        c <- getClient
        out <- S.runContainer c (request ["sh", "-c", "echo out; echo err >&2"]) {containerCreateRequestTty = Just True}
        S.outputExitCode out @?= 0
        S.outputStderr out @?= ""
        S.outputStdout out @?= "out\r\nerr\r\n"
    , testCase "an image that is there is not pulled again; a missing one fails" $ do
        c <- getClient
        S.ensureImage c "docker-hs/test:latest"
        r <- try (S.pullImage c "docker-engine-test/no-such-image:latest" (const (pure ())))
        case r of
          Left (DockerStatusError _ _ _) -> pure ()
          Left (DockerProgressError _ _) -> pure ()
          Left e -> assertFailure ("another error: " ++ show e)
          Right () -> assertFailure "pulled an image that does not exist"
    , testCase "exec in a running container" $ do
        c <- getClient
        S.withContainer c (request ["sleep", "30"]) $ \cid -> do
          containerStart c cid mkContainerStartParams
          out <- S.execIn c cid ["sh", "-c", "echo hi; exit 2"]
          out @?= S.Output 2 "hi\n" ""
    , testCase "copy files in and out" $ do
        c <- getClient
        S.withContainer c (request ["true"]) $ \cid -> do
          S.copyTo c cid "/tmp" [("a.txt", "A"), ("sub/b.txt", "B")]
          one <- S.copyFrom c cid "/tmp/a.txt"
          one @?= [("a.txt", "A")]
          dir <- S.copyFrom c cid "/tmp/sub"
          dir @?= [("sub/b.txt", "B")]
    , testCase "build an image, and get its id" $ do
        c <- getClient
        context <- S.tarArchive [("Dockerfile", "FROM docker-hs/test:latest\nLABEL built=simple\n")]
        image <- S.buildImage c context mkImageBuildParams {imageBuildParamsTag = Just "docker-engine-test/simple:latest"} (const (pure ()))
        inspected <- imageInspect c image mkImageInspectParams
        imageInspectId inspected @?= image
        void (imageDelete c "docker-engine-test/simple:latest" mkImageDeleteParams)
    , testCase "a failed build step is thrown" $ do
        c <- getClient
        context <- S.tarArchive [("Dockerfile", "FROM docker-hs/test:latest\nRUN exit 7\n")]
        r <- try (S.buildImage c context mkImageBuildParams (const (pure ())))
        case r of
          Left (DockerProgressError _ _) -> pure ()
          Left e -> assertFailure ("another error: " ++ show e)
          Right i -> assertFailure ("built " ++ show i)
    , testCase "a network and a volume are removed afterwards" $ do
        c <- getClient
        nid <- S.withNetwork c (mkNetworkCreateRequest "docker-engine-simple-net") $ \nid -> do
          n <- networkInspect c nid mkNetworkInspectParams
          networkName n @?= "docker-engine-simple-net"
          pure nid
        orNotFound (networkInspect c nid mkNetworkInspectParams) >>= assertBool "network gone" . null
        v <- S.withVolume c mkVolumeCreateOptions {volumeCreateOptionsName = Just "docker-engine-simple-vol"} $ \v -> do
          _ <- volumeInspect c v mkVolumeInspectParams
          pure v
        orNotFound (volumeInspect c v mkVolumeInspectParams) >>= assertBool "volume gone" . null
    , testCase "follow events" $ do
        c <- getClient
        seen <- newEmptyMVar
        let filters = Map.fromList [("type", ["container"]), ("label", ["test=docker-engine-simple"])]
        bracket
          (forkIO (S.followEvents c filters (\e -> when (eventMessageAction e == Just "create") (void (tryPutMVar seen ())))))
          killThread
          $ \_ -> do
            -- Let the stream open before the event.
            threadDelay 300000
            S.withContainer c (request ["true"]) (const (pure ()))
            timeout 10000000 (takeMVar seen) >>= assertBool "a create event" . (== Just ())
    ]
