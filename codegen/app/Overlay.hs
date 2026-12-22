{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

-- | What the generated API says that the spec does not: a type for each
-- kind of id, fields the daemon always sends though the spec does not
-- require them, enums the spec leaves as strings, and readable names for
-- terse query parameters.
--
-- Every entry names a definition and a field of the spec: 'applyOverlay'
-- fails if one is missing, so that a new spec cannot drop an entry
-- unnoticed.
module Overlay
  ( applyOverlay,
    pathIdType,
    paramSuffix,
    paramEnum,
    requiredBody,
  )
where

import Control.Monad (forM_, unless)
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as T
import Schema
import System.Exit (die)

-- | The id types, with what they name.
idTypes :: [(Text, Text)]
idTypes =
  [ ("ContainerId", "A container's id, or its name."),
    ("ExecId", "An exec instance's id."),
    ("ImageRef", "An image's name, as @alpine:3@, or its id."),
    ("NetworkId", "A network's id, or its name."),
    ("VolumeName", "A volume's name."),
    ("NodeId", "A swarm node's id, or its name."),
    ("ServiceId", "A swarm service's id, or its name."),
    ("TaskId", "A swarm task's id."),
    ("SecretId", "A swarm secret's id, or its name."),
    ("ConfigId", "A swarm config's id, or its name."),
    ("PluginName", "A plugin's name.")
  ]

-- | The id type of an operation's path parameter, by the path's first
-- segment.
pathIdType :: Text -> Maybe Text
pathIdType path = case filter (not . T.null) (T.splitOn "/" path) of
  (resource : _) -> lookup resource byResource
  [] -> Nothing
  where
    byResource =
      [ ("containers", "ContainerId"),
        ("exec", "ExecId"),
        ("images", "ImageRef"),
        ("distribution", "ImageRef"),
        ("networks", "NetworkId"),
        ("volumes", "VolumeName"),
        ("nodes", "NodeId"),
        ("services", "ServiceId"),
        ("tasks", "TaskId"),
        ("secrets", "SecretId"),
        ("configs", "ConfigId"),
        ("plugins", "PluginName")
      ]

-- | Fields that hold an id, by definition and key.
idFields :: [((Text, Text), Text)]
idFields =
  [ (("ContainerCreateResponse", "Id"), "ContainerId"),
    (("ContainerSummary", "Id"), "ContainerId"),
    (("ContainerInspectResponse", "Id"), "ContainerId"),
    (("ContainerInspectResponse", "Image"), "ImageRef"),
    (("ContainerSummary", "ImageID"), "ImageRef"),
    (("ExecInspectResponse", "ID"), "ExecId"),
    (("ExecInspectResponse", "ContainerID"), "ContainerId"),
    (("ImageSummary", "Id"), "ImageRef"),
    (("ImageInspect", "Id"), "ImageRef"),
    (("NetworkCreateResponse", "Id"), "NetworkId"),
    (("Network", "Id"), "NetworkId"),
    (("EndpointSettings", "NetworkID"), "NetworkId"),
    (("Volume", "Name"), "VolumeName"),
    (("Node", "ID"), "NodeId"),
    (("Service", "ID"), "ServiceId"),
    (("Task", "ID"), "TaskId"),
    (("Task", "NodeID"), "NodeId"),
    (("Task", "ServiceID"), "ServiceId"),
    (("Secret", "ID"), "SecretId"),
    (("Config", "ID"), "ConfigId"),
    (("Plugin", "Name"), "PluginName")
  ]

-- | Fields the spec leaves optional that the daemon always sends, as seen
-- in the answers of Docker 29 at API v1.44.
alwaysSent :: [(Text, Text)]
alwaysSent =
  [ ("ContainerCreateResponse", "Id"),
    ("ContainerSummary", "Id"),
    ("ContainerSummary", "Names"),
    ("ContainerSummary", "Image"),
    ("ContainerSummary", "ImageID"),
    ("ContainerSummary", "Created"),
    ("ContainerSummary", "State"),
    ("ContainerSummary", "Status"),
    ("ContainerSummary", "Labels"),
    ("ContainerInspectResponse", "Id"),
    ("ContainerInspectResponse", "Name"),
    ("ContainerInspectResponse", "Created"),
    ("ContainerInspectResponse", "Image"),
    ("ContainerInspectResponse", "State"),
    ("ContainerInspectResponse", "Config"),
    ("ContainerInspectResponse", "HostConfig"),
    ("ContainerInspectResponse", "NetworkSettings"),
    ("ContainerState", "Status"),
    ("ContainerState", "Running"),
    ("ContainerState", "ExitCode"),
    ("ExecInspectResponse", "ID"),
    ("ExecInspectResponse", "ContainerID"),
    ("ExecInspectResponse", "Running"),
    ("NetworkCreateResponse", "Id"),
    ("Network", "Id"),
    ("Network", "Name"),
    ("Network", "Created"),
    ("Network", "Scope"),
    ("Network", "Driver"),
    ("ImageInspect", "Id"),
    ("ImageInspect", "Architecture"),
    ("ImageInspect", "Os")
  ]

-- | Fields the spec types as a string that hold one of an enum's values.
enumFields :: [((Text, Text), Text)]
enumFields =
  [ (("ContainerSummary", "State"), "ContainerStateStatus")
  ]

-- | Enums of query parameters, declared here, by name: their
-- constructors and values.
paramEnums :: [(Text, Maybe Text, [(Text, Text)])]
paramEnums =
  [ ( "ContainerWaitCondition",
      Just "What 'containerWait' waits for.",
      [ ("ContainerWaitConditionNotRunning", "not-running"),
        ("ContainerWaitConditionNextExit", "next-exit"),
        ("ContainerWaitConditionRemoved", "removed")
      ]
    )
  ]

-- | The enum of a query parameter, by operation and name.
paramEnum :: Text -> Text -> Maybe Text
paramEnum "ContainerWait" "condition" = Just "ContainerWaitCondition"
paramEnum _ _ = Nothing

-- | The name of a query parameter's field after the operation's, where the
-- spec's is terse or run together.
paramSuffix :: Text -> Text -> Maybe Text
paramSuffix opId name = case (opId, name) of
  ("ImageBuild", "t") -> Just "Tag"
  ("ImageBuild", "q") -> Just "Quiet"
  (_, "t") -> Just "Timeout"
  (_, "v") -> Just "RemoveVolumes"
  (_, "h") -> Just "Height"
  (_, "w") -> Just "Width"
  _ -> lookup name runTogether
  where
    runTogether =
      [ ("buildargs", "BuildArgs"),
        ("cachefrom", "CacheFrom"),
        ("cpuperiod", "CpuPeriod"),
        ("cpuquota", "CpuQuota"),
        ("cpusetcpus", "CpusetCpus"),
        ("cpushares", "CpuShares"),
        ("extrahosts", "ExtraHosts"),
        ("forcerm", "ForceRm"),
        ("memswap", "MemSwap"),
        ("networkmode", "NetworkMode"),
        ("nocache", "NoCache"),
        ("noprune", "NoPrune"),
        ("shmsize", "ShmSize")
      ]

-- | Whether an operation's body is required though the spec does not say
-- so: every JSON body (a record whose fields are all optional is given
-- as its @mk...@), and the archives a build, a load and a plugin are
-- made from. A pull ('imageCreate') takes none.
requiredBody :: Text -> Bool -> Bool
requiredBody opId isBytes = not isBytes || opId `elem` ["ImageBuild", "ImageLoad", "PluginCreate"]

-- | The declarations with the overlay applied, or a failure naming the
-- entries the spec no longer has.
applyOverlay :: Map.Map Text Decl -> IO (Map.Map Text Decl)
applyOverlay decls0 = do
  let keyed = [k | (k, _) <- idFields] <> alwaysSent <> [k | (k, _) <- enumFields]
      missing = [d <> "." <> k | (d, k) <- keyed, not (hasField d k)]
  unless (null missing) (die ("overlay entries the spec does not have: " <> T.unpack (T.intercalate ", " missing)))
  forM_ [e | (_, e) <- enumFields] $ \e ->
    unless (Map.member e decls0) (die ("overlay enum the spec does not have: " <> T.unpack e))
  let withIds = foldr (\(n, doc) -> Map.insert n (Newtype (Just (Prose doc)))) decls0 idTypes
      withEnums = foldr (\(n, doc, cs) -> Map.insert n (Enum (Prose <$> doc) cs)) withIds paramEnums
  pure (Map.mapWithKey adjust withEnums)
  where
    hasField d k = case Map.lookup d decls0 of
      Just (Record _ fs) -> any ((== k) . fieldKey) fs
      _ -> False
    adjust d = \case
      Record doc fs -> Record doc (map (adjustField d) fs)
      other -> other
    adjustField d f =
      let k = (d, fieldKey f)
          retyped = case lookup k idFields <> lookup k enumFields of
            Just n -> mapBase (const (TRef n)) (fieldTy f)
            Nothing -> fieldTy f
          sent = if k `elem` alwaysSent then unMaybe retyped else retyped
       in f {fieldTy = sent}
    mapBase g (TMaybe t) = TMaybe (g t)
    mapBase g t = g t
    unMaybe (TMaybe t) = t
    unMaybe t = t
