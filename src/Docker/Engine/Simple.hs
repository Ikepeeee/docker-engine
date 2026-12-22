{-# LANGUAGE OverloadedStrings #-}

-- | Common tasks, each made of the operations of "Docker.Engine": running a
-- container to completion, pulling an image if it is missing, running a
-- command in a container, copying files, building an image, and creating
-- what is removed afterwards.
--
-- These choose a policy where the operations leave it open (a container
-- that 'runContainer' runs is always removed; a failure in a stream of
-- progress is thrown), so they are not re-exported by "Docker.Engine".
-- Import this module beside it:
--
-- > import qualified Docker.Engine as D
-- > import qualified Docker.Engine.Simple as D
-- >
-- > main :: IO ()
-- > main = do
-- >   c <- D.clientFromEnv
-- >   D.ensureImage c "alpine:3"
-- >   out <- D.runContainer c D.mkContainerCreateRequest
-- >     { D.containerCreateRequestImage = Just "alpine:3"
-- >     , D.containerCreateRequestCmd = Just ["echo", "hello"]
-- >     }
-- >   print (D.outputExitCode out, D.outputStdout out)
module Docker.Engine.Simple
  ( -- * Output
    Output (..),

    -- * Containers
    runContainer,
    withContainer,
    execIn,

    -- * Images
    pullImage,
    ensureImage,
    buildImage,

    -- * Files
    tarArchive,
    copyTo,
    copyFrom,

    -- * Networks and volumes
    withNetwork,
    withVolume,

    -- * Events
    followEvents,
  )
where

import           Control.Exception        (bracket, throwIO)
import           Data.ByteString          (ByteString)
import qualified Data.ByteString.Lazy     as BL
import           Data.IORef               (newIORef, readIORef, writeIORef)
import           Data.Map.Strict          (Map)
import qualified Data.Map.Strict          as Map
import           Data.Maybe               (fromMaybe)
import           Data.Text                (Text)
import qualified Data.Text                as T

import qualified Codec.Archive.Tar        as Tar
import qualified Codec.Archive.Tar.Entry  as Tar

import           Docker.Engine.Client
import           Docker.Engine.Operations
import           Docker.Engine.Stream
import           Docker.Engine.Types

-- | What a container or an exec wrote, and how it exited.
data Output = Output
  { outputExitCode :: Int
  , outputStdout   :: ByteString
    -- | What it wrote to stderr; empty with a TTY, whose output is all
    -- stdout.
  , outputStderr   :: ByteString
  }
  deriving (Eq, Show)

-- | Create a container, start it, wait for it to exit, read its output,
-- and remove it, also if any of that fails. The image must be there:
-- see 'ensureImage'.
runContainer :: Client -> ContainerCreateRequest -> IO Output
runContainer c req = withContainer c req $ \cid -> do
  containerStart c cid mkContainerStartParams
  waited <- containerWait c cid mkContainerWaitParams {containerWaitParamsCondition = Just ContainerWaitConditionNotRunning}
  (out, err) <-
    containerLogs
      c
      cid
      mkContainerLogsParams {containerLogsParamsStdout = Just True, containerLogsParamsStderr = Just True}
      (readStdoutStderr (fromMaybe False (containerCreateRequestTty req)))
  pure (Output (fromIntegral (containerWaitResponseStatusCode waited)) out err)

-- | Create a container, give its id to the action, and remove it, with
-- its anonymous volumes, when the action returns or throws, running or
-- not. The action starts it if it should run.
withContainer :: Client -> ContainerCreateRequest -> (ContainerId -> IO a) -> IO a
withContainer c req = bracket create remove
  where
    create = containerCreateResponseId <$> containerCreate c req mkContainerCreateParams
    remove cid =
      ignoreNotFound $
        containerDelete
          c
          cid
          mkContainerDeleteParams
            { containerDeleteParamsForce = Just True
            , containerDeleteParamsRemoveVolumes = Just True
            }

-- | Run a command in a running container, without a TTY, and give what it
-- wrote and its exit code.
execIn :: Client -> ContainerId -> [Text] -> IO Output
execIn c cid cmd = do
  created <-
    containerExec
      c
      cid
      mkExecConfig
        { execConfigCmd = Just cmd
        , execConfigAttachStdout = Just True
        , execConfigAttachStderr = Just True
        }
      mkContainerExecParams
  let eid = ExecId (idResponseId created)
  (out, err) <- execStart c eid mkExecStartConfig mkExecStartParams (readStdoutStderr False)
  inspected <- execInspect c eid mkExecInspectParams
  case execInspectResponseExitCode inspected of
    Just code -> pure (Output code out err)
    Nothing -> throwIO (DockerDecodeError ("GET /exec/" <> execIdToText eid <> "/json") "the exec ended without an exit code")

-- | Pull an image, as @alpine:3@, giving each progress message to the
-- action. A failure the daemon reports in the stream of progress, though
-- it answered 200, is thrown as a 'DockerProgressError'. A name without a
-- tag pulls every tag of it: give one.
pullImage :: Client -> Text -> (CreateImageInfo -> IO ()) -> IO ()
pullImage c image progress =
  imageCreate
    c
    Nothing
    mkImageCreateParams {imageCreateParamsFromImage = Just image}
    (eachProgress progress)

-- | Pull an image unless it is there already.
ensureImage :: Client -> Text -> IO ()
ensureImage c image = do
  found <- orNotFound (imageInspect c (ImageRef image) mkImageInspectParams)
  case found of
    Just _ -> pure ()
    Nothing -> pullImage c image (const (pure ()))

-- | Build an image from a context, a tar archive with a @Dockerfile@ (see
-- 'tarArchive'), giving each progress message to the action, and give
-- the built image's id. A failed step is thrown as a
-- 'DockerProgressError'; the intermediate containers of a failed build
-- are removed.
buildImage :: Client -> Body -> ImageBuildParams -> (BuildInfo -> IO ()) -> IO ImageRef
buildImage c context params progress = do
  built <- newIORef Nothing
  imageBuild
    c
    context
    params {imageBuildParamsForceRm = Just (fromMaybe True (imageBuildParamsForceRm params))}
    ( eachProgress $ \m -> do
        mapM_ (writeIORef built . Just) (buildInfoAux m >>= imageIDID)
        progress m
    )
  readIORef built
    >>= maybe (throwIO (DockerDecodeError "POST /build" "the build reported no image id")) (pure . ImageRef)

-- | A tar archive of files, by their paths in it, as a build context or
-- what 'copyTo' copies. A path that a tar archive cannot hold throws a
-- 'DockerConfigError'.
tarArchive :: [(FilePath, BL.ByteString)] -> IO Body
tarArchive files = do
  entries <- mapM entry files
  pure (bodyBytes (Tar.write entries))
  where
    entry (path, content) = case Tar.toTarPath False path of
      Left why -> throwIO (DockerConfigError ("cannot archive " <> show path <> ": " <> why))
      Right p -> pure (Tar.fileEntry p content)

-- | Copy files into a directory of a container, by their paths under it.
copyTo :: Client -> ContainerId -> FilePath -> [(FilePath, BL.ByteString)] -> IO ()
copyTo c cid dir files = do
  archive <- tarArchive files
  putContainerArchive c cid archive (mkPutContainerArchiveParams (T.pack dir))

-- | The files of a path in a container, a file or a directory, by their
-- paths in the archive the daemon makes of it: a file's name, or the
-- directory's name and the paths under it. Only regular files are given.
copyFrom :: Client -> ContainerId -> FilePath -> IO [(FilePath, BL.ByteString)]
copyFrom c cid path = do
  archive <- containerArchive c cid (mkContainerArchiveParams (T.pack path)) (readAll . streamRead)
  either
    (throwIO . DockerDecodeError ("GET /containers/" <> containerIdToText cid <> "/archive"))
    pure
    (Tar.foldEntries keep (Right []) (const (Left "it is not a tar archive")) (Tar.read (BL.fromStrict archive)))
  where
    keep e acc = case Tar.entryContent e of
      Tar.NormalFile content _ -> ((Tar.entryPath e, content) :) <$> acc
      _ -> acc

-- | Create a network, give its id to the action, and remove it when the
-- action returns or throws.
withNetwork :: Client -> NetworkCreateRequest -> (NetworkId -> IO a) -> IO a
withNetwork c req = bracket create remove
  where
    create = networkCreateResponseId <$> networkCreate c req mkNetworkCreateParams
    remove nid = ignoreNotFound (networkDelete c nid mkNetworkDeleteParams)

-- | Create a volume, give its name to the action, and remove it when the
-- action returns or throws.
withVolume :: Client -> VolumeCreateOptions -> (VolumeName -> IO a) -> IO a
withVolume c opts = bracket create remove
  where
    create = volumeName <$> volumeCreate c opts mkVolumeCreateParams
    remove v = ignoreNotFound (volumeDelete c v mkVolumeDeleteParams {volumeDeleteParamsForce = Just True})

-- | Give each event the filters match to the action, as it comes, until
-- the connection ends or the action throws: bound it with
-- @System.Timeout.timeout@, or run it in a thread to kill. Filters are as
-- @[("type", ["container"]), ("label", ["k=v"])]@.
followEvents :: Client -> Map Text [Text] -> (EventMessage -> IO ()) -> IO ()
followEvents c filters k =
  systemEvents
    c
    mkSystemEventsParams {systemEventsParamsFilters = if Map.null filters then Nothing else Just filters}
    (eachJsonLine k)
