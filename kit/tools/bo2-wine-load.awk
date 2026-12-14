# One snapshot before BO2 starts. Ignore brief startup spikes. macOS ps
# reports CPU time as minutes:seconds.hundredths. Never log command lines.
$1 + 0 >= 80 && $2 ~ /^[0-9]+:[0-9]+/ && $2 + 0 >= 5 {
  if (tolower($3) == "winedevice.exe" ||
      tolower($4) ~ /(^|[\\\/])winedevice\.exe$/) {
    count++
    total += $1
  }
}
END {
  if (count)
    printf "Siliconium: %d Wine device helper(s) using %.0f%% CPU before BO2 startup. If play stutters, check for unused Wine sessions in Activity Monitor.\n", count, total
}
