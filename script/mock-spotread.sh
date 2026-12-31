#!/bin/bash
# Simulate selected spotread 3.5.0 prompts with synthetic readings and flat spectra
#
# The phrases are the literals held in the spotread 3.5.0 program. Where blank lines fall, and the lines
# of the ready menu an instrument leaves out, have not been checked against a recorded session of any instrument.
# docs/argyll-reflective-instruments.json lists what is unconfirmed for each.
#
#   LIGHTPRESS_MOCK_INSTRUMENT  the instrument to imitate, by its id in mock-instruments.tsv (required)
#   LIGHTPRESS_MOCK_DELAY     seconds before a reading takes itself (whole seconds; 0, the default, waits for a key)
#   LIGHTPRESS_MOCK_FAULTS    problems to stage once each, as READING:kind with kind one of misread, position,
#                           calibrate (default "3:misread")
#   LIGHTPRESS_MOCK_READINGS  file of readings to return in turn, one "X Y Z L a b" per line, repeating
set -euo pipefail
[ -t 0 ] && [ -t 1 ] || exit 71
filter="";spectrum=0;calibrate=1;once=0;one_file="";space=Lab;relative=0;slots=""
# An unflagged filename could be an input for -R, -i, -I or -Q
log=${LIGHTPRESS_MOCK_LOG:-}
for arg in "$@"; do
  if [ "$once" = pending ]; then once=1; case "$arg" in -*) ;; *) one_file=$arg;continue;; esac; fi
  case "$arg" in
    -Fn) filter=n;; -F5) filter=5;; -Fu) filter=u;; -Fp) filter=p;; -F6) filter=6;;
    -s|-S) spectrum=1;; -N) calibrate=0;; -O) once=pending;;
    -rw|-ew|-eb|-pw|-pb) relative=1;;
    -x) space=Yxy;; -h) space=LCh;; -u) space=Yuv;;
  esac
done
instrument=$(awk -F'\t' -v id="${LIGHTPRESS_MOCK_INSTRUMENT:-}" '$1==id' "$(dirname "$0")/mock-instruments.tsv")
[ -n "$instrument" ] || { echo "mock-spotread: set LIGHTPRESS_MOCK_INSTRUMENT to an id in mock-instruments.tsv"; exit 64; }
IFS=$'\t' read -r id name reads filters spectral calibration banner <<< "$instrument"
if [ "$spectral" != yes ] && [ "$spectrum" = 1 ]; then
  printf 'Need spectral information for custom illuminant or observer\r\nand instrument doesn\x27t support it\r\n'
  exit 1
fi
delay=${LIGHTPRESS_MOCK_DELAY:-0}
faults=" ${LIGHTPRESS_MOCK_FAULTS-3:misread} "
readings=("41.129953 43.066378 31.262763 71.600000 -1.199999 6.300000" "14.021670 9.865530 3.584536 37.600001 31.899994 22.099999" "78.531555 81.604457 66.240762 92.400000 -0.300001 1.000000")
if [ -n "${LIGHTPRESS_MOCK_READINGS:-}" ]; then
  readings=()
  while IFS= read -r line || [ -n "$line" ]; do [ -n "$line" ] && readings+=("$line"); done < "$LIGHTPRESS_MOCK_READINGS"
  [ "${#readings[@]}" -gt 0 ] || { echo "mock-spotread: no readings in '$LIGHTPRESS_MOCK_READINGS'"; exit 1; }
fi

pressed=""
# Simulate the instrument switch on a timed read failure and exit on an untimed failure
key() {
  local status=0
  IFS= read -r -s -n 1 "$@" pressed || status=$?
  # A Bash 3.2 timeout can return 1 with the previous key still set
  if [ "$status" -ne 0 ]; then if [ $# -gt 0 ]; then pressed=""; else exit 0; fi; fi
}
white() {
  if [ "$id" = dtp22 ]; then
    printf '%s\r\n' "$calibration"
    sleep 0.5
    printf 'Calibration complete\r\n'
    return
  fi
  printf '%s\r\n and then hit any key to continue,\r\n or hit Esc or Q to abort: ' "$calibration"
  key
  case "$pressed" in q|Q|$'\e') printf '\r\nSpot read got abort or error from calibration\r\n'; exit 1;; esac
  printf '\r\nCalibration complete\r\n'
}

save_spectrum() {
  local path=$1 temp
  [ ! -e "$path" ] && [ ! -L "$path" ] || return 1
  temp=$(mktemp "$(dirname "$path")/.lightpress-spectrum.XXXXXX") || return 1
  set -- $last
  # Flat spectra exercise file parsing only
  if awk -v y="$2" 'BEGIN {
      print "SPECT"
      print "DESCRIPTOR \"Simulated spot reading\""
      print "ORIGINATOR \"Lightpress Printer Profiler scripted instrument\""
      print "SPECTRAL_BANDS 36\nSPECTRAL_START_NM 380\nSPECTRAL_END_NM 730\nSPECTRAL_NORM 100"
      print "NUMBER_OF_FIELDS 36\nBEGIN_DATA_FORMAT"
      for (nm=380; nm<=730; nm+=10) printf "%sSPEC_%d", (nm==380 ? "" : " "), nm
      print "\nEND_DATA_FORMAT\nNUMBER_OF_SETS 1\nBEGIN_DATA"
      for (band=0; band<36; band++) printf "%s%g", (band ? " " : ""), y
      print "\nEND_DATA"
    }' > "$temp" && ln "$temp" "$path"; then rm -f "$temp"; return 0; fi
  rm -f "$temp"
  return 1
}

printf 'Connecting to the instrument ..\r\n'
[ -n "$banner" ] && printf '%s\n' "$banner" | awk -F'|' '{for(k=1;k<=NF;k++)printf "%s\r\n",$k}'
case "$filters" in *"$filter"*) ;; *) printf 'Setting requested filter not supported by instrument\r\n'; exit 1;; esac
printf 'Init instrument success !\r\n\r\n'
if [ -n "$log" ]; then
  if [ -e "$log" ] || [ -L "$log" ]; then
    printf 'Choose a new log file. The destination already exists.\r\n'
    exit 1
  fi
  set -C
  exec 3>"$log"
  set +C
  printf 'Reading\tX\tY\tZ\tL*\ta*\tb*\n' >&3
fi

if [ "$calibrate" = 1 ]; then white; [ "$once" = 0 ] || exit 0; fi
taken=0;attempt=0;last=""
while :; do
  if [ "$relative" = 1 ]; then printf '\r\nPlace instrument on white reference spot,\r\n'; else printf '\r\nPlace instrument on spot to be measured,\r\n'; fi
  printf "and hit [A-Z] to read white and setup FWA compensation (keyed to letter)\r\n[a-z] to read and make FWA compensated reading from keyed reference\r\n"
  printf "'r' to set reference, 's' to save spectrum,\r\n'h' to toggle high res., 'k' to do a calibration\r\n"
  printf 'Hit ESC or Q to exit, instrument switch or any other key to take a reading: '
  if [ "$delay" -gt 0 ]; then key -t "$delay"; else key; fi
  printf '\r\n'
  case "$pressed" in
    q|Q|$'\e') printf '\r\nSpot read stopped at user request!\r\n'
       [ "$reads" = xy ] && exit 0
       printf 'Hit Esc or Q to give up, any other key to retry:'
       key
       case "$pressed" in q|Q|$'\e') exit 0;; *) continue;; esac;;
    k) printf '\r\nDoing a calibration\r\n'; white; continue;;
    h) printf '\r\n Instrument set to high resolution spectrum mode\r\n'; continue;;
    r) if [ -n "$last" ]; then set -- $last; printf '\r\n Reference is now XYZ: %s %s %s Lab: %s %s %s\r\n' "$@"; else printf '\r\n No previous reading to use as reference\r\n'; fi; continue;;
    s) printf '\r\nEnter filename (ie. xxxx.sp): '; IFS= read -r name || exit 0
       if [ -z "$name" ]; then printf '\r\nNo filename, nothing saved\r\n'
       elif [ -z "$last" ] || [ "$spectrum" = 0 ]; then printf '\r\nNo previous spectral reading to save to file (Use -s flag ?)\r\n'
       elif save_spectrum "$name"; then printf "\r\nWriting file '%s' succeeded\r\n" "$name"; else printf "\r\nWriting file '%s' failed\r\n" "$name"; fi; continue;;
  esac
  attempt=$((taken+1))
  staged=""
  for kind in misread position calibrate; do
    case "$faults" in *" $attempt:$kind "*) staged=$kind; faults=${faults/ $attempt:$kind / };; esac
  done
  case "$staged" in
    misread) printf '\r\n\r\nSpot read failed due to misread (Sample read failure)\r\n';;
    position) printf '\r\n\r\nSpot read failed due to the sensor being in the wrong position\r\n(Sensor should be in surface position)\r\n'; continue;;
    calibrate) printf '\r\n\r\nSpot read failed because instruments needs calibration.\r\n'; white; continue;;
  esac
  if [ -n "$staged" ]; then
    printf 'Hit Esc or Q to give up, any other key to retry:'
    key
    printf '\r\n'
    case "$pressed" in q|Q|$'\e') printf '\r\nSpot read stopped at user request!\r\n'; exit 0;; esac
    continue
  fi
  case "$pressed" in
    [A-Z]) slots="$slots$pressed"
      printf "\r\nMeasured media to setup FWA compensation slot '%s'\r\nFWA content = 0.010000\r\n" "$pressed"
      continue;;
    [a-z]) slot=$(printf '%s' "$pressed" | tr '[:lower:]' '[:upper:]')
      case "$slots" in *"$slot"*) ;; *) printf "\r\nUnable to apply FWA compensation because it wasn't set up\r\n";; esac;;
  esac
  if [ "$relative" = 1 ]; then
    printf '\r\n Making result XYZ: 90.0 95.0 82.0, D50 Lab: 98.0 0.0 0.0 white reference.\r\n'
    relative=0
    continue
  fi
  last=${readings[$((taken % ${#readings[@]}))]}
  taken=$((taken+1))
  set -- $last
  # spotread emits the spectrum before its result
  if [ "$spectrum" = 1 ]; then
    printf '\r\nSpectrum from 380.000 to 730.000 nm in 36 steps\r\n'
    awk -v y="$2" 'BEGIN{for(k=0;k<36;k++)printf "%s%g",(k?", ":""),y;printf "\r\n"}'
  fi
  printf '\r\n Result is XYZ: %s %s %s, ' "$1" "$2" "$3"
  if [ "$space" = Lab ]; then printf 'D50 Lab: %s %s %s\r\n' "$4" "$5" "$6"
  else printf '%s\n' "$last" | awk -v space="$space" '{
      if (space=="LCh") {h=atan2($6,$5)*180/atan2(0,-1);printf "D50 LCh: %g %g %g\r\n",$4,sqrt($5*$5+$6*$6),(h<0?h+360:h)}
      if (space=="Yxy") {t=$1+$2+$3;printf "Yxy: %g %g %g\r\n",$2,(t?$1/t:0),(t?$2/t:0)}
      if (space=="Yuv") {t=$1+15*$2+3*$3;printf "Yuv: %g %g %g\r\n",$2,(t?4*$1/t:0),(t?9*$2/t:0)}
    }'
  fi
  [ -n "$log" ] && printf '%d\t%s\t%s\t%s\t%s\t%s\t%s\n' "$taken" "$@" >&3
  if [ "$once" != 0 ]; then
    if [ -n "$one_file" ]; then [ "$spectrum" = 1 ] && save_spectrum "$one_file" || exit 1; fi
    exit 0
  fi
done
