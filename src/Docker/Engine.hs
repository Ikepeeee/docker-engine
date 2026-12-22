-- | A client of the Docker Engine API v1.44.
--
-- > {-# LANGUAGE OverloadedStrings #-}
-- >
-- > import Docker.Engine
-- >
-- > main :: IO ()
-- > main = do
-- >   client <- clientFromEnv
-- >   created <- containerCreate client
-- >     mkContainerCreateRequest
-- >       { containerCreateRequestImage = Just "alpine:3"
-- >       , containerCreateRequestCmd = Just ["echo", "hello"]
-- >       }
-- >     mkContainerCreateParams
-- >   let cid = containerCreateResponseId created
-- >   containerStart client cid mkContainerStartParams
-- >   _ <- containerWait client cid mkContainerWaitParams
-- >   (out, err) <- containerLogs client cid
-- >     mkContainerLogsParams {containerLogsParamsStdout = Just True, containerLogsParamsStderr = Just True}
-- >     (readStdoutStderr False)
-- >   print (out, err)
-- >   containerDelete client cid mkContainerDeleteParams
--
-- The operations ("Docker.Engine.Operations") and the types
-- ("Docker.Engine.Types") are generated from the API's Swagger definition;
-- "Docker.Engine.Client" connects to the daemon and "Docker.Engine.Stream"
-- reads streamed answers.
--
-- The functions are named after Docker's operation ids, which are not always
-- the names one looks for: pulling an image is 'imageCreate', creating an
-- exec is 'containerExec', and copying files is 'putContainerArchive' and
-- 'containerArchive'. The README has a table of tasks and functions.
--
-- The names are long and many, so importing it qualified reads well:
--
-- > import qualified Docker.Engine as D
module Docker.Engine
  ( module Docker.Engine.Client
  , module Docker.Engine.Operations
  , module Docker.Engine.Stream
  , module Docker.Engine.Types
  ) where

import           Docker.Engine.Client
import           Docker.Engine.Operations
import           Docker.Engine.Stream
import           Docker.Engine.Types
