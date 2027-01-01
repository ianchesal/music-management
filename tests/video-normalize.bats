#!/usr/bin/env bats

# Tests for bin/video-normalize. ffmpeg and ffprobe are mocked, except in the
# last test, which is skipped when they aren't installed.

setup() {
    TMP="$(mktemp -d)"
    REAL_PATH="$PATH"
    mkdir -p "$TMP/repo/bin" "$TMP/mocks" "$TMP/in/other" "$TMP/out"
    # Run a copy, so a .env in the real repo can't affect the tests.
    cp "${BATS_TEST_DIRNAME}/../bin/video-normalize" "$TMP/repo/bin/"
    SCRIPT="$TMP/repo/bin/video-normalize"
    unset VIDEO_NORMALIZE_DIR

    cat > "$TMP/mocks/ffprobe" <<'MOCK'
#!/usr/bin/env bash
[[ "$*" == *noaudio* ]] && echo '{"streams":[]}' || echo '{"streams":[{"index":1}]}'
MOCK
    # Measuring prints loudnorm's JSON; writing creates the last argument.
    cat > "$TMP/mocks/ffmpeg" <<'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$FFMPEG_LOG"
if [[ "${*: -1}" == - ]]; then
    loudness=-30.25
    [[ "$*" == *silent* ]] && loudness=-inf
    cat >&2 <<JSON
{
	"input_i" : "$loudness",
	"input_tp" : "-20.00",
	"input_lra" : "5.25",
	"input_thresh" : "-40.00",
	"target_offset" : "0.10"
}
JSON
else
    out="${*: -1}"
    echo data > "${out#file:}"
    [[ "$*" != *broken* ]]
fi
MOCK
    chmod +x "$TMP/mocks/"*
    export FFMPEG_LOG="$TMP/ffmpeg.log"
    touch "$FFMPEG_LOG"
    export PATH="$TMP/mocks:$PATH"
}

teardown() {
    rm -rf "$TMP"
}

@test "writes a copy using the measured loudness and requested codec settings" {
    touch "$TMP/in/it's a show.mkv"
    run "$SCRIPT" -o "$TMP/out" "$TMP/in/it's a show.mkv"
    [ "$status" -eq 0 ]
    [ -f "$TMP/out/it's a show.mkv" ]
    grep -q "I=-16:TP=-2:LRA=5.25:measured_I=-30.25:" "$FFMPEG_LOG"
    grep -q -- "-c:a aac -b:a 256k -ar 48000" "$FFMPEG_LOG"
}

@test "reads paths from stdin" {
    touch "$TMP/in/a.mp4" "$TMP/in/b.mov"
    printf '%s\n' "$TMP/in/a.mp4" "$TMP/in/b.mov" > "$TMP/list.txt"
    run "$SCRIPT" -o "$TMP/out" < "$TMP/list.txt"
    [ "$status" -eq 0 ]
    [ -f "$TMP/out/a.mp4" ]
    [ -f "$TMP/out/b.mov" ]
}

@test "formats that don't hold AAC become mkv" {
    touch "$TMP/in/a.webm"
    run "$SCRIPT" -o "$TMP/out" "$TMP/in/a.webm"
    [ "$status" -eq 0 ]
    [ -f "$TMP/out/a.mkv" ]
}

@test "warns and skips when the output already exists" {
    touch "$TMP/in/a.mp4"
    echo original > "$TMP/out/a.mp4"
    run "$SCRIPT" -o "$TMP/out" "$TMP/in/a.mp4"
    [ "$status" -eq 0 ]
    [[ "$output" == *"WARN  skipping"*"a.mp4 already exists in"* ]]
    [[ "$output" == *"0 normalized, 1 skipped, 0 failed"* ]]
    [ "$(cat "$TMP/out/a.mp4")" = original ]
    [ ! -s "$FFMPEG_LOG" ]
}

@test "warning names the earlier video when two share a name" {
    touch "$TMP/in/a.mp4" "$TMP/in/other/a.mp4"
    run "$SCRIPT" -o "$TMP/out" "$TMP/in/a.mp4" "$TMP/in/other/a.mp4"
    [ "$status" -eq 0 ]
    [[ "$output" == *"made from $TMP/in/a.mp4 in this run"* ]]
}

@test "carries on past failures, cleans up and exits non-zero" {
    touch "$TMP/in/broken.mp4" "$TMP/in/noaudio.mp4" "$TMP/in/good.mp4"
    run "$SCRIPT" -o "$TMP/out" "$TMP/in/missing.mp4" "$TMP/in/broken.mp4" \
        "$TMP/in/noaudio.mp4" "$TMP/in/good.mp4"
    [ "$status" -eq 1 ]
    [[ "$output" == *"1 normalized, 0 skipped, 3 failed"* ]]
    [ "$(ls -A "$TMP/out")" = good.mp4 ]
}

@test "silent tracks are passed through" {
    touch "$TMP/in/silent.mp4"
    run "$SCRIPT" -o "$TMP/out" "$TMP/in/silent.mp4"
    [ "$status" -eq 0 ]
    grep -q -- "-filter:a:0 anull" "$FFMPEG_LOG"
}

@test "output directory: flag beats environment beats .env" {
    touch "$TMP/in/a.mp4"
    mkdir "$TMP/from flag" "$TMP/from env" "$TMP/from file"
    echo "VIDEO_NORMALIZE_DIR=\"$TMP/from file\"" > "$TMP/repo/.env"

    run "$SCRIPT" "$TMP/in/a.mp4"
    [ "$status" -eq 0 ]
    [ -f "$TMP/from file/a.mp4" ]

    VIDEO_NORMALIZE_DIR="$TMP/from env" run "$SCRIPT" "$TMP/in/a.mp4"
    [ "$status" -eq 0 ]
    [ -f "$TMP/from env/a.mp4" ]

    VIDEO_NORMALIZE_DIR="$TMP/from env" run "$SCRIPT" -o "$TMP/from flag" "$TMP/in/a.mp4"
    [ "$status" -eq 0 ]
    [ -f "$TMP/from flag/a.mp4" ]
}

@test "missing output directory and bad options are errors" {
    run "$SCRIPT" -o "$TMP/nope" "$TMP/in/a.mp4"
    [ "$status" -eq 1 ]
    [[ "$output" == *"output directory not found"* ]]
    run "$SCRIPT" -z
    [ "$status" -eq 2 ]
    [[ "$output" == *"usage:"* ]]
}

@test "real ffmpeg: output lands within 1 LU of -16 LUFS" {
    export PATH="$REAL_PATH"
    command -v ffmpeg >/dev/null && command -v ffprobe >/dev/null || skip "ffmpeg not installed"
    ffmpeg -nostdin -v error -f lavfi -i testsrc2=s=160x120:d=5 \
        -f lavfi -i "sine=440:d=5,volume=0.15" -c:v mpeg4 -c:a aac "$TMP/in/real.mp4"
    run "$SCRIPT" -o "$TMP/out" "$TMP/in/real.mp4"
    [ "$status" -eq 0 ]
    loudness=$(ffmpeg -nostdin -hide_banner -nostats -i "$TMP/out/real.mp4" \
        -af ebur128 -f null - 2>&1 | awk '$1 == "I:" { value = $2 } END { print value }')
    awk -v l="$loudness" 'BEGIN { exit !(l > -17 && l < -15) }'
}
