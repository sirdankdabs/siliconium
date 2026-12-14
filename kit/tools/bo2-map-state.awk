# A LAN session can connect, then immediately fail validation. Require
# ordered progress and distinguish the normal post-match disconnect.
BEGIN {
  fastfile = "Loading fastfile \047?" map "\047?([^a-z0-9_]|$)"
  zombies = (map ~ /^zm_/)
}
/COM_ERROR|EXE_CLIENT_FIELD_MISMATCH/ { failed = 1 }
$0 ~ fastfile { loaded = 1 }
loaded && /client '.*' connected/ { connected = 1 }
connected && /server lui checksum: 0x0*[1-9A-Fa-f]/ { validated = 1 }
zombies && validated && /SV_Shutdown: EXE_MATCHENDED/ { ended = 1 }
/EXE_DISCONNECTED/ && !ended { failed = 1 }
END {
  if (failed) print "failed"
  else if (ended) print "ended"
  else if (connected && (!zombies || validated)) print "ready"
  else print "loading"
}
