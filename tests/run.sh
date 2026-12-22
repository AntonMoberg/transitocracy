#!/bin/bash
# Run the test suite in parallel from WSL or Git Bash.
#
#   tests/run.sh                 every tests/*_smoke.gd and *_regression.gd
#   tests/run.sh foo_smoke bar   only these (with or without .gd)
#   JOBS=8 GODOT=/path/to/godot tests/run.sh
#
# Tests share generated worlds cached by tests/test_world.gd; the runner
# generates them first, so they are only rebuilt after a script change.
#
# A GDScript runtime error aborts the test's function without quitting Godot,
# which used to leave the test hanging until its timeout. The runner watches
# each log and stops a test as soon as it reports a SCRIPT ERROR.
# Logs and summary.txt go to $OUT (default: a temp folder, printed at the end).

set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GODOT="${GODOT:-/mnt/c/Program Files (x86)/Godot/Godot_v4.7.2-stable_mono_win64_console.exe}"
JOBS="${JOBS:-8}"
LIMIT="${LIMIT:-300}"
WORLDS="${WORLDS:-1729 8752568}" # seeds tests load
OUT="${OUT:-$(mktemp -d)}"
mkdir -p "$OUT"
: > "$OUT/summary.txt"
# The traffic core is C#: build it first (DOTNET overrides the SDK's path).
DOTNET="${DOTNET:-/mnt/c/Program Files/dotnet/dotnet.exe}"
if [ -x "$DOTNET" ]; then
	CSPROJ="$ROOT/Transitocracy.csproj"
	if command -v wslpath >/dev/null 2>&1; then CSPROJ="$(wslpath -w "$CSPROJ")"; fi
	if ! "$DOTNET" build "$CSPROJ" -nologo -v q > "$OUT/dotnet_build.log" 2>&1; then
		echo "C# build failed: see $OUT/dotnet_build.log"; tail -20 "$OUT/dotnet_build.log"; exit 1
	fi
fi
# Godot on Windows wants a Windows project path.
if command -v wslpath >/dev/null 2>&1; then PROJECT="$(wslpath -w "$ROOT")"; else PROJECT="$ROOT"; fi

tests=()
if [ $# -gt 0 ]; then
	for name in "$@"; do tests+=("${name%.gd}.gd"); done
else
	for path in "$ROOT"/tests/*_smoke.gd "$ROOT"/tests/*_regression.gd; do [ -e "$path" ] && tests+=("$(basename "$path")"); done
fi

stop_test() {
	# Killing the WSL side does not stop the Windows process; match its command line.
	if command -v powershell.exe >/dev/null 2>&1; then
		powershell.exe -NoProfile -Command "Get-CimInstance Win32_Process -Filter \"Name like 'Godot%' and CommandLine like '%tests/$1%'\" | Invoke-CimMethod -MethodName Terminate" >/dev/null 2>&1
	fi
	kill "$2" 2>/dev/null
}

run_one() {
	local name="$1" log="$OUT/$1.log" started=$SECONDS status="pass" attempt
	# Godot now and then exits at once, printing nothing past its banner, when
	# several start together: such a run is retried once.
	for attempt in 1 2; do
		status="pass"
		run_attempt "$name" "$log" # sets status
		if [ "$status" = "fail" ] && [ "$attempt" = 1 ] && ! grep -qv '^Godot Engine\|^$' "$log"; then
			continue
		fi
		break
	done
	printf "%-14s %4ds  %s\n" "$status" $((SECONDS - started)) "$name" | tee -a "$OUT/summary.txt"
}

run_attempt() {
	local name="$1" log="$2"
	"$GODOT" --headless --path "$PROJECT" --script "res://tests/$name" > "$log" 2>&1 &
	local pid=$!
	while kill -0 "$pid" 2>/dev/null; do
		if grep -q "SCRIPT ERROR" "$log"; then
			sleep 1 # let the backtrace reach the log
			stop_test "$name" "$pid"; status="script-error"; break
		fi
		if [ $((SECONDS - started)) -ge "$LIMIT" ]; then
			stop_test "$name" "$pid"; status="timeout"; break
		fi
		sleep 1
	done
	wait "$pid" 2>/dev/null
	local code=$?
	if [ "$status" = "pass" ] && { [ "$code" -ne 0 ] || grep -q "^ERROR" "$log"; }; then status="fail"; fi
}

# Generate the shared test worlds (tests/test_world.gd) once, in parallel,
# before the tests load them; this is quick when they are already cached.
warm_started=$SECONDS
for world in $WORLDS; do
	"$GODOT" --headless --path "$PROJECT" --script "res://tests/test_world.gd" -- "$world" > "$OUT/world_$world.log" 2>&1 &
done
wait
echo "Test worlds ready in $((SECONDS - warm_started))s"

export -f run_one run_attempt stop_test
export GODOT PROJECT OUT LIMIT
printf "%s\n" "${tests[@]}" | xargs -P "$JOBS" -I{} bash -c 'run_one "$@"' _ {}
echo
echo "Wall time: $((SECONDS))s"
failed=$(grep -vc "^pass" "$OUT/summary.txt")
echo "${#tests[@]} tests, $failed not passing. Logs: $OUT"
grep -v "^pass" "$OUT/summary.txt" | sort
[ "$failed" -eq 0 ]
