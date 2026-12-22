{-# LANGUAGE OverloadedStrings   #-}
{-# LANGUAGE ScopedTypeVariables #-}

-- | Integration tests of "Docker.Engine" against a running daemon: the
-- generated operations reach their endpoints, and what the daemon answers
-- decodes as the generated types.
module Engine (engineTests) where

import           Control.Exception     (bracket, throwIO, try)
import qualified Data.ByteString.Lazy  as BL
import           Data.IORef            (modifyIORef', newIORef, readIORef)
import qualified Data.Aeson            as JSON
import qualified Data.Map.Strict       as Map
import           Data.Maybe            (mapMaybe)
import qualified Data.Text             as T
import           Test.Tasty
import           Test.Tasty.HUnit

import qualified Codec.Archive.Tar      as Tar
import qualified Codec.Archive.Tar.Entry as Tar
import           Network.HTTP.Client   (HttpException (..))

import           Docker.Engine

engineTests :: IO Client -> TestTree
engineTests getClient =
  testGroup
    "Docker.Engine against the daemon"
    [ testCase "ping" $ do
        c <- getClient
        (body, headers) <- systemPing c mkSystemPingParams
        body @?= "OK"
        assertBool ("an Api-Version header in " ++ show headers) (lookup "Api-Version" headers /= Nothing)
    , testCase "version and info" $ do
        c <- getClient
        v <- systemVersion c mkSystemVersionParams
        assertBool "an API version" (systemVersionApiVersion v /= Nothing)
        _ <- systemInfo c mkSystemInfoParams
        pure ()
    , testCase "list and inspect" $ do
        c <- getClient
        _ <- containerList c mkContainerListParams {containerListParamsAll = Just True}
        images <- imageList c mkImageListParams
        assertBool "the test image is listed" (any (elem "docker-hs/test:latest" . imageSummaryRepoTags) images)
        -- An image name with a slash is one path segment, escaped.
        image <- imageInspect c "docker-hs/test:latest" mkImageInspectParams
        assertBool "its tag" (maybe False (elem "docker-hs/test:latest") (imageInspectRepoTags image))
        _ <- imageHistory c "docker-hs/test:latest" mkImageHistoryParams
        _ <- networkList c mkNetworkListParams
        bridge <- networkInspect c "bridge" mkNetworkInspectParams
        networkName bridge @?= "bridge"
        _ <- volumeList c mkVolumeListParams
        _ <- systemDataUsage c mkSystemDataUsageParams
        pure ()
    , testCase "an unknown container is a 404" $ do
        c <- getClient
        r <- try (containerInspect c "docker-engine-no-such-container" mkContainerInspectParams)
        case r of
          Left (DockerStatusError _ code _) -> code @?= 404
          Left e -> assertFailure ("another error: " ++ show e)
          Right _ -> assertFailure "inspected a container that does not exist"
    , testCase "run a container and read its output" $ do
        c <- getClient
        withContainer c $ \cid -> do
          containerStart c cid mkContainerStartParams
          status <- containerWait c cid mkContainerWaitParams
          containerWaitResponseStatusCode status @?= 0
          -- Stopping a stopped container is a 304, which is no error.
          containerStop c cid mkContainerStopParams
          out <- containerLogs c cid mkContainerLogsParams {containerLogsParamsStdout = Just True, containerLogsParamsStderr = Just True}
            (readFrames . streamRead)
          out @?= [(Stdout, "123\n")]
          split <- containerLogs c cid mkContainerLogsParams {containerLogsParamsStdout = Just True, containerLogsParamsStderr = Just True}
            (readStdoutStderr False)
          split @?= ("123\n", "")
          info <- containerInspect c cid mkContainerInspectParams
          let config = containerInspectResponseConfig info
          (containerConfigLabels config >>= Map.lookup "test") @?= Just "docker-engine"
    , testCase "the callback's own exception passes through" $ do
        c <- getClient
        withContainer c $ \cid -> do
          containerStart c cid mkContainerStartParams
          _ <- containerWait c cid mkContainerWaitParams
          r <- try $ containerLogs c cid mkContainerLogsParams {containerLogsParamsStdout = Just True}
            (\_ -> throwIO (InvalidUrlException "mine" "thrown by the callback"))
          case r of
            Left (InvalidUrlException "mine" _) -> pure ()
            Left e -> assertFailure ("changed into " ++ show e)
            Right () -> assertFailure "the exception was lost"
    , testCase "a running container without changes has an empty list of them" $ do
        c <- getClient
        withContainerRunning c ["sleep", "30"] $ \cid -> do
          -- The daemon answers null, not [].
          containerChanges c cid mkContainerChangesParams >>= (@?= [])
    , testCase "the stat of a path in a container is in a header" $ do
        c <- getClient
        withContainer c $ \cid -> do
          headers <- containerArchiveInfo c cid (mkContainerArchiveInfoParams "/etc/hostname")
          assertBool ("a path stat in " ++ show headers) (lookup "X-Docker-Container-Path-Stat" headers /= Nothing)
    , testCase "filter containers by label" $ do
        c <- getClient
        withContainer c $ \cid -> do
          found <- containerList c mkContainerListParams
            { containerListParamsAll = Just True
            , containerListParamsFilters = Just (Map.fromList [("label", ["test=docker-engine"])])
            }
          map containerSummaryId found @?= [cid]
    , testCase "create and remove a network" $ do
        c <- getClient
        created <- networkCreate c (mkNetworkCreateRequest "docker-engine-test")
          { networkCreateRequestLabels = Just (Map.fromList [("test", "docker-engine")]) }
          mkNetworkCreateParams
        let nid = networkCreateResponseId created
        network <- networkInspect c nid mkNetworkInspectParams
        networkId network @?= nid
        networkLabels network @?= Just (Map.fromList [("test", "docker-engine")])
        networkDelete c nid mkNetworkDeleteParams
    , testCase "pull an image, reading its progress" $ do
        c <- getClient
        messages <- imageCreate c Nothing mkImageCreateParams
          { imageCreateParamsFromImage = Just "hello-world"
          , imageCreateParamsTag = Just "latest"
          }
          (readJsonLines . streamRead)
        assertBool "some progress" (not (null messages))
        mapMaybe progressError (messages :: [JSON.Value]) @?= []
    , testCase "pull an image, each typed progress message as it comes" $ do
        c <- getClient
        seen <- newIORef (0 :: Int)
        imageCreate c Nothing mkImageCreateParams
          { imageCreateParamsFromImage = Just "hello-world"
          , imageCreateParamsTag = Just "latest"
          }
          (eachProgress (\(_ :: CreateImageInfo) -> modifyIORef' seen (+ 1)))
        readIORef seen >>= assertBool "some progress" . (> 0)
    , testCase "build an image with build args and labels" $ do
        c <- getClient
        let dockerfile = "FROM docker-hs/test:latest\nARG GREETING\nLABEL greeting=$GREETING\n"
            tag = "docker-engine-test/build:latest"
        context <- either (assertFailure . show) pure (Tar.toTarPath False "Dockerfile")
        let archive = Tar.write [Tar.fileEntry context dockerfile]
        messages <- imageBuild c (bodyBytes archive) mkImageBuildParams
          { imageBuildParamsTag = Just tag
          , imageBuildParamsBuildArgs = Just (Map.fromList [("GREETING", "hello")])
          , imageBuildParamsLabels = Just (Map.fromList [("test", "docker-engine")])
          , imageBuildParamsRm = Just True
          }
          (readJsonLines . streamRead)
        mapMaybe progressError (messages :: [BuildInfo]) @?= []
        -- The built image's id is in the aux message.
        assertBool "an image id" (not (null (mapMaybe (\m -> buildInfoAux m >>= imageIDID) messages)))
        image <- imageInspect c (ImageRef tag) mkImageInspectParams
        let labels = imageInspectConfig image >>= imageConfigLabels
        (labels >>= Map.lookup "greeting") @?= Just "hello"
        (labels >>= Map.lookup "test") @?= Just "docker-engine"
        _ <- imageDelete c (ImageRef tag) mkImageDeleteParams
        pure ()
    , testCase "a failed pull reports its error in the stream" $ do
        c <- getClient
        r <- try $ imageCreate c Nothing mkImageCreateParams
          { imageCreateParamsFromImage = Just "docker-engine-test/no-such-image"
          , imageCreateParamsTag = Just "latest"
          }
          (eachProgress (\(_ :: CreateImageInfo) -> pure ()))
        case r of
          -- The daemon may refuse before streaming, or stream the error.
          Left (DockerStatusError _ _ _) -> pure ()
          Left (DockerProgressError _ _) -> pure ()
          Left e -> assertFailure ("another error: " ++ show e)
          Right () -> assertFailure "the pull did not fail"
    , testCase "copy a file into a container and out again" $ do
        c <- getClient
        withContainer c $ \cid -> do
          name <- either (assertFailure . show) pure (Tar.toTarPath False "greeting.txt")
          putContainerArchive c cid (bodyBytes (Tar.write [Tar.fileEntry name "hello\n"])) (mkPutContainerArchiveParams "/tmp")
          out <- containerArchive c cid (mkContainerArchiveParams "/tmp/greeting.txt") (readAll . streamRead)
          -- Not gzipped, though http-client would ask for it.
          case Tar.foldEntries (:) [] (const []) (Tar.read (BL.fromStrict out)) of
            [entry] | Tar.NormalFile content _ <- Tar.entryContent entry -> content @?= "hello\n"
            other -> assertFailure ("entries: " ++ show (length other))
    , testCase "typed ids, enums and fields the daemon always sends" $ do
        c <- getClient
        withContainerRunning c ["sleep", "30"] $ \cid -> do
          info <- containerInspect c cid mkContainerInspectParams
          containerInspectResponseId info @?= cid
          containerStateStatus (containerInspectResponseState info) @?= ContainerStateStatusRunning
          containerStateRunning (containerInspectResponseState info) @?= True
          [summary] <- containerList c mkContainerListParams {containerListParamsFilters = Just (Map.fromList [("id", [containerIdToText cid])])}
          containerSummaryState summary @?= ContainerStateStatusRunning
          created <- containerExec c cid mkExecConfig {execConfigCmd = Just ["sh", "-c", "echo out; echo err >&2; exit 3"], execConfigAttachStdout = Just True, execConfigAttachStderr = Just True} mkContainerExecParams
          let eid = ExecId (idResponseId created)
          (out, err) <- execStart c eid mkExecStartConfig mkExecStartParams (readStdoutStderr False)
          (out, err) @?= ("out\n", "err\n")
          exec <- execInspect c eid mkExecInspectParams
          execInspectResponseID exec @?= eid
          execInspectResponseContainerID exec @?= cid
          execInspectResponseExitCode exec @?= Just 3
          containerKill c cid mkContainerKillParams
          waited <- containerWait c cid mkContainerWaitParams {containerWaitParamsCondition = Just ContainerWaitConditionNotRunning}
          assertBool "killed" (containerWaitResponseStatusCode waited /= 0)
    , testCase "a missing container is Nothing with orNotFound" $ do
        c <- getClient
        orNotFound (containerInspect c "docker-engine-no-such-container" mkContainerInspectParams) >>= (@?= Nothing) . fmap (const ())
        ignoreNotFound (containerDelete c "docker-engine-no-such-container" mkContainerDeleteParams)
    ]

-- | Create a container of the test image, which echoes $TEST, labelled,
-- and remove it afterwards.
withContainer :: Client -> (ContainerId -> IO a) -> IO a
withContainer c = withContainerOf c Nothing

-- | Create a container of the test image running a command, start it, and
-- remove it afterwards.
withContainerRunning :: Client -> [T.Text] -> (ContainerId -> IO a) -> IO a
withContainerRunning c cmd k = withContainerOf c (Just cmd) $ \cid -> do
  containerStart c cid mkContainerStartParams
  k cid

withContainerOf :: Client -> Maybe [T.Text] -> (ContainerId -> IO a) -> IO a
withContainerOf c cmd = bracket create remove
  where
    create = containerCreateResponseId <$> containerCreate c
      mkContainerCreateRequest
        { containerCreateRequestImage = Just "docker-hs/test:latest"
        , containerCreateRequestCmd = cmd
        , containerCreateRequestEnv = Just ["TEST=123"]
        , containerCreateRequestLabels = Just (Map.fromList [("test", "docker-engine")])
        }
      mkContainerCreateParams
    remove cid = containerDelete c cid mkContainerDeleteParams {containerDeleteParamsForce = Just True}
