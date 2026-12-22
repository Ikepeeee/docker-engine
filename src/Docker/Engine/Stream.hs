{-# LANGUAGE OverloadedStrings #-}

-- | Reading the bodies of the operations that stream them. Each reader
-- here takes the action that gives the next chunk, as
-- 'Docker.Engine.Client.streamRead' of the answer, and an empty one at
-- its end: @readFrames (streamRead resp)@.
--
-- A container without a TTY multiplexes its output: 'frames' splits it
-- into what it wrote to stdout and to stderr. Pulling, pushing, building
-- and loading images, and events, answer with one JSON value per line:
-- 'jsonLines' decodes them, and 'progressError' finds the failure a pull
-- or build reports in its stream though its status is 200.
module Docker.Engine.Stream
  ( -- * Callbacks
    -- | Each of these is a callback to give a streaming operation as it
    -- is, as @containerLogs c cid params (eachFrame (\\_ b -> B.putStr b))@.
    eachFrame,
    eachJsonLine,
    eachProgress,
    readOutput,
    readStdoutStderr,

    -- * Multiplexed output
    StdStream (..),
    frames,
    readFrames,
    splitOutput,

    -- * JSON lines
    jsonLines,
    readJsonLines,

    -- * Progress messages
    ProgressMessage (..),

    -- * Readers
    forEach,
    foldStream,
    collect,

    -- * Bytes
    readAll,
  )
where

import           Control.Exception     (throwIO)
import qualified Data.Aeson            as JSON
import qualified Data.Aeson.KeyMap     as KM
import           Data.Bits             (shiftL, (.|.))
import           Data.ByteString       (ByteString)
import qualified Data.ByteString       as B
import qualified Data.ByteString.Char8 as BC
import           Data.IORef            (newIORef, readIORef, writeIORef)
import           Data.Text             (Text)

import           Docker.Engine.Core    (DockerError (..),
                                        StreamResponse (..))
import           Docker.Engine.Types   (BuildInfo (..), CreateImageInfo (..),
                                        ErrorDetail (..), PushImageInfo (..))

-- | Where a frame of multiplexed output was written. 'Systemerr' carries
-- the daemon's own error, as of a failed exec.
data StdStream = Stdin | Stdout | Stderr | Systemerr
  deriving (Eq, Show)

-- | A reader of the frames of multiplexed output, one per call, Nothing at
-- the end. A frame is an 8-byte header (the stream, three zero bytes, a
-- big-endian length) and that many bytes.
--
-- Only a container without a TTY multiplexes its output: read that of one
-- with @Tty@ set with 'readAll'. A header that is not a frame's, or a
-- stream that ends inside a frame, throws a 'DockerDecodeError'.
frames :: IO ByteString -> IO (IO (Maybe (StdStream, ByteString)))
frames body = do
  buffer <- newIORef B.empty
  let -- Read until n bytes are buffered, concatenating once.
      fill n = do
        have <- readIORef buffer
        if B.length have >= n
          then pure True
          else do
            let go acc len
                  | len >= n = pure (True, acc)
                  | otherwise = do
                      chunk <- body
                      if B.null chunk then pure (False, acc) else go (chunk : acc) (len + B.length chunk)
            (ok, chunks) <- go [] (B.length have)
            writeIORef buffer (B.concat (have : reverse chunks))
            pure ok
      take' n = do
        have <- readIORef buffer
        let (a, b) = B.splitAt n have
        writeIORef buffer b
        pure a
      next = do
        ok <- fill 8
        if not ok
          then do
            rest <- readIORef buffer
            if B.null rest then pure Nothing else broken "it ends inside a frame's header"
          else do
            header <- take' 8
            stream <- maybe (broken ("a frame cannot start with " <> show (B.unpack header) <> "; is it a TTY's output?")) pure (streamOf header)
            let size = B.foldl' (\acc w -> (acc `shiftL` 8) .|. fromIntegral w) (0 :: Int) (B.drop 4 header)
            complete <- fill size
            if not complete
              then broken "it ends inside a frame"
              else do
                payload <- take' size
                pure (Just (stream, payload))
  pure next
  where
    broken = throwIO . DockerDecodeError "a multiplexed stream"
    streamOf header
      | B.take 3 (B.drop 1 header) /= B.replicate 3 0 = Nothing
      | otherwise = case B.index header 0 of
          0 -> Just Stdin
          1 -> Just Stdout
          2 -> Just Stderr
          3 -> Just Systemerr
          _ -> Nothing

-- | Every frame of multiplexed output, in order.
readFrames :: IO ByteString -> IO [(StdStream, ByteString)]
readFrames body = frames body >>= collect

-- | A reader of a body with one JSON value per line, Nothing at the end.
-- Blank lines are skipped, and a line may end with CRLF.
jsonLines :: JSON.FromJSON a => IO ByteString -> IO (IO (Maybe a))
jsonLines body = do
  buffer <- newIORef B.empty
  let next = do
        have <- readIORef buffer
        case BC.elemIndex '\n' have of
          Just i -> do
            let (line, rest) = B.splitAt i have
            writeIORef buffer (B.drop 1 rest)
            if blank line then next else Just <$> decode line
          Nothing -> more [have]
      -- Read chunks until one has a newline, concatenating once.
      more acc = do
        chunk <- body
        if B.null chunk
          then do
            let rest = B.concat (reverse acc)
            writeIORef buffer B.empty
            if blank rest then pure Nothing else Just <$> decode rest
          else
            if BC.elem '\n' chunk
              then writeIORef buffer (B.concat (reverse (chunk : acc))) >> next
              else more (chunk : acc)
  pure next
  where
    blank = B.all (`B.elem` " \r\n\t")
    decode line = either (throwIO . DockerDecodeError "a JSON line") pure (JSON.eitherDecodeStrict line)

-- | Every value of a body with one JSON value per line.
readJsonLines :: JSON.FromJSON a => IO ByteString -> IO [a]
readJsonLines body = jsonLines body >>= collect

-- | A message of the progress a pull, a push or a build streams: a
-- t'CreateImageInfo', a t'PushImageInfo' or a t'BuildInfo', or any as a
-- 'JSON.Value'.
class JSON.FromJSON a => ProgressMessage a where
  -- | The error the message reports, as a failed pull or build does with
  -- @{"errorDetail": {...}, "error": "..."}@ though its status is 200.
  progressError :: a -> Maybe Text

instance ProgressMessage JSON.Value where
  progressError (JSON.Object o) = case KM.lookup "error" o of
    Just (JSON.String e) -> Just e
    _ -> case KM.lookup "errorDetail" o of
      Just (JSON.Object d) | Just (JSON.String e) <- KM.lookup "message" d -> Just e
      _ -> Nothing
  progressError _ = Nothing

instance ProgressMessage BuildInfo where
  progressError m = orDetail (buildInfoError m) (buildInfoErrorDetail m)

instance ProgressMessage CreateImageInfo where
  progressError m = orDetail (createImageInfoError m) (createImageInfoErrorDetail m)

instance ProgressMessage PushImageInfo where
  progressError = pushImageInfoError

orDetail :: Maybe Text -> Maybe ErrorDetail -> Maybe Text
orDetail (Just e) _ = Just e
orDetail Nothing d = d >>= errorDetailMessage

-- | The whole of a body.
readAll :: IO ByteString -> IO ByteString
readAll body = B.concat <$> go []
  where
    go acc = do
      chunk <- body
      if B.null chunk then pure (reverse acc) else go (chunk : acc)

-- | Every value of a reader, in order.
collect :: IO (Maybe a) -> IO [a]
collect next = reverse <$> foldStream next [] (\acc a -> pure (a : acc))

-- | Run the action on every value of a reader, as 'frames' or
-- 'jsonLines' gives one, as it comes.
forEach :: IO (Maybe a) -> (a -> IO ()) -> IO ()
forEach next k = foldStream next () (const k)

-- | Fold the values of a reader as they come.
foldStream :: IO (Maybe a) -> s -> (s -> a -> IO s) -> IO s
foldStream next s0 k = go s0
  where
    go s = next >>= maybe (pure s) (\a -> k s a >>= go)

-- | Run the action on every frame of multiplexed output as it comes, as
-- the logs of a container without a TTY: see 'frames'.
eachFrame :: (StdStream -> ByteString -> IO ()) -> StreamResponse -> IO ()
eachFrame k resp = do
  next <- frames (streamRead resp)
  forEach next (uncurry k)

-- | Run the action on every JSON line as it comes, as events.
eachJsonLine :: JSON.FromJSON a => (a -> IO ()) -> StreamResponse -> IO ()
eachJsonLine k resp = do
  next <- jsonLines (streamRead resp)
  forEach next k

-- | Run the action on every progress message of a pull, push or build as
-- it comes, and throw a 'DockerProgressError' at one that reports an
-- error, so that a failure in the stream fails as one before it does:
--
-- > imageCreate c Nothing mkImageCreateParams {imageCreateParamsFromImage = Just "alpine:3"}
-- >   (eachProgress (\m -> print (createImageInfoStatus m)))
eachProgress :: ProgressMessage a => (a -> IO ()) -> StreamResponse -> IO ()
eachProgress k resp = eachJsonLine (\m -> maybe (k m) (throwIO . DockerProgressError (streamRequest resp)) (progressError m)) resp

-- | The output of a container or exec: split into its frames if it has no
-- TTY, or else all of it as one 'Stdout' chunk, since a TTY's output is
-- not multiplexed. The answer's content type cannot tell which: that of a
-- non-TTY exec is raw though it is multiplexed.
readOutput :: Bool -> StreamResponse -> IO [(StdStream, ByteString)]
readOutput True resp = do
  out <- readAll (streamRead resp)
  pure [(Stdout, out) | not (B.null out)]
readOutput False resp = readFrames (streamRead resp)

-- | The output of a container or exec, as 'readOutput' reads it, as what it
-- wrote to stdout and to stderr.
readStdoutStderr :: Bool -> StreamResponse -> IO (ByteString, ByteString)
readStdoutStderr tty resp = splitOutput <$> readOutput tty resp

-- | What frames hold for stdout and for stderr, each concatenated. The
-- daemon's own errors ('Systemerr') go with stderr.
splitOutput :: [(StdStream, ByteString)] -> (ByteString, ByteString)
splitOutput fs =
  ( B.concat [b | (Stdout, b) <- fs]
  , B.concat [b | (s, b) <- fs, s == Stderr || s == Systemerr]
  )
