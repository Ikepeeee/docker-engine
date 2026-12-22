{-# LANGUAGE OverloadedStrings   #-}
{-# LANGUAGE ScopedTypeVariables #-}

-- | Answers a real daemon gave, recorded by @scripts/capture-fixtures.sh@,
-- decoded into the generated types without a daemon. Each must decode,
-- and encode to what decodes to the same value.
module Fixtures (fixtureTests) where

import qualified Data.Aeson           as JSON
import qualified Data.ByteString      as B
import qualified Data.ByteString.Char8 as BC
import qualified Data.Map.Strict      as Map
import           Data.Text            (Text)
import qualified Data.Text            as T
import           Test.Tasty
import           Test.Tasty.HUnit

import           Docker.Engine

-- | The fixture's name, which the script and the type share.
name :: String
name = "docker-engine-fixture"

-- | The label the script gave to all it made.
label :: Map.Map Text Text -> Assertion
label labels = Map.lookup "docker-engine-fixture" labels @?= Just "1"

-- | A file of one JSON value.
one ::
  forall a.
  (JSON.FromJSON a, JSON.ToJSON a, Eq a, Show a) =>
  FilePath ->
  (a -> Assertion) ->
  TestTree
one file check = testCase file $ do
  bytes <- B.readFile ("tests/fixtures/" ++ file)
  x :: a <- decodes bytes
  check x

-- | A file of JSON lines, as the daemon streams progress and events.
many ::
  forall a.
  (JSON.FromJSON a, JSON.ToJSON a, Eq a, Show a) =>
  FilePath ->
  ([a] -> Assertion) ->
  TestTree
many file check = testCase file $ do
  bytes <- B.readFile ("tests/fixtures/" ++ file)
  xs :: [a] <- traverse decodes (filter (not . B.null) (BC.lines bytes))
  assertBool "no lines" (not (null xs))
  check xs

decodes :: (JSON.FromJSON a, JSON.ToJSON a, Eq a, Show a) => B.ByteString -> IO a
decodes bytes = case JSON.eitherDecodeStrict bytes of
  Left e -> assertFailure e
  Right x -> do
    JSON.eitherDecode (JSON.encode x) @?= Right x
    pure x

fixtureTests :: TestTree
fixtureTests =
  testGroup
    "a daemon's answers"
    [ one "container-create.json" $ \(x :: ContainerCreateResponse) ->
        assertBool "an id" (containerIdToText (containerCreateResponseId x) /= "")
    , one "container-list.json" $ \xs -> case xs of
        [x] -> do
          containerSummaryState x @?= ContainerStateStatusRunning
          label (containerSummaryLabels x)
        _ -> assertFailure ("not one container: " ++ show (length xs))
    , one "container-inspect.json" $ \x -> do
        containerInspectResponseName x @?= "/" <> T.pack name
        containerStateStatus (containerInspectResponseState x) @?= ContainerStateStatusRunning
    , one "container-top.json" $ \x ->
        assertBool "titles" (maybe False (not . null) (containerTopResponseTitles x))
    , one "container-changes.json" $ \(xs :: [FilesystemChange]) ->
        assertBool "/tmp/hi added" (any ((== "/tmp/hi") . filesystemChangePath) xs)
    , one "container-wait.json" $ \x ->
        assertBool "a status" (containerWaitResponseStatusCode x >= 0)
    , one "exec-inspect.json" $ \x ->
        execInspectResponseExitCode x @?= Just 0
    , one "image-inspect.json" $ \x ->
        assertBool "tagged" (maybe False ("alpine:3.20" `elem`) (imageInspectRepoTags x))
    , one "image-history.json" $ \(xs :: [ImageHistoryResponseItem]) ->
        assertBool "layers" (not (null xs))
    , one "image-list.json" $ \(xs :: [ImageSummary]) ->
        assertBool "alpine" (any (elem "alpine:3.20" . imageSummaryRepoTags) xs)
    , many "image-create.jsonl" $ \(xs :: [CreateImageInfo]) ->
        assertBool "a status" (any ((/= Nothing) . createImageInfoStatus) xs)
    , many "image-build.jsonl" $ \(xs :: [BuildInfo]) ->
        assertBool "output" (any ((/= Nothing) . buildInfoStream) xs)
    , one "network-create.json" $ \(x :: NetworkCreateResponse) ->
        assertBool "an id" (networkIdToText (networkCreateResponseId x) /= "")
    , one "network-inspect.json" $ \x -> do
        networkName x @?= T.pack name
        label (maybe Map.empty id (networkLabels x))
    , one "network-list.json" $ \xs ->
        map networkName xs @?= [T.pack name]
    , one "volume-create.json" $ \x ->
        volumeName x @?= VolumeName (T.pack name)
    , one "volume-inspect.json" $ \x ->
        volumeName x @?= VolumeName (T.pack name)
    , one "volume-list.json" $ \x ->
        fmap (map volumeName) (volumeListResponseVolumes x) @?= Just [VolumeName (T.pack name)]
    , one "system-version.json" $ \x ->
        assertBool "an API version" (systemVersionApiVersion x /= Nothing)
    , one "system-info.json" $ \x ->
        systemInfoName x @?= Just "docker-host"
    , one "system-df.json" $ \x ->
        fmap length (systemDataUsageResponseContainers x) @?= Just 1
    , many "system-events.jsonl" $ \(xs :: [EventMessage]) ->
        assertBool "the container started" (any ((== Just "start") . eventMessageAction) xs)
    ]
