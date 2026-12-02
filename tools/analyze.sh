#!/usr/bin/env bash
# Static analysis and tests, the same steps as CI (.github/workflows/ci.yml).
#
#   tools/analyze.sh
#
# Tools come from the PATH or from these variables:
#   FLUTTER       flutter binary (default: flutter)
#   CLANG_TIDY    clang-tidy (default: clang-tidy)
#   CLANG_FORMAT  clang-format (default: clang-format)
#   CPPCHECK      cppcheck (default: cppcheck)
# The platform view plugin (native/src/grabber_view.cc) needs the
# ivi-homescreen headers; it is compiled and checked only when this is set:
#   IHS_SOURCE_DIR  ivi-homescreen checkout (shared/include is enough)
#   REQUIRE_IHS=1   fail instead of skipping the plugin without it (CI)
set -euo pipefail

cd "$(dirname "$0")/.."
FLUTTER=${FLUTTER:-flutter}
CLANG_TIDY=${CLANG_TIDY:-clang-tidy}
CLANG_FORMAT=${CLANG_FORMAT:-clang-format}
CPPCHECK=${CPPCHECK:-cppcheck}
BUILD=${BUILD:-build/analyze}
ASAN_BUILD=${ASAN_BUILD:-build/asan}

ihs_args=()
if [[ -n "${IHS_SOURCE_DIR:-}" ]]; then
  ihs_args=(-DIHS_SOURCE_DIR="$IHS_SOURCE_DIR")
elif [[ "${REQUIRE_IHS:-0}" == 1 ]]; then
  echo "REQUIRE_IHS=1, but IHS_SOURCE_DIR is not set" >&2
  exit 1
fi

step() { printf '\n== %s\n' "$*"; }

step "dart format"
"$FLUTTER" pub get >/dev/null
dart_bin="$(dirname "$(command -v "$FLUTTER")")/dart"
"$dart_bin" format --output=none --set-exit-if-changed lib test

step "flutter analyze"
"$FLUTTER" analyze --fatal-infos

step "flutter test"
"$FLUTTER" test

step "clang-format"
mapfile -t native_files < <(git ls-files 'native/*.cc' 'native/*.h')
"$CLANG_FORMAT" --dry-run --Werror "${native_files[@]}"

step "native build and tests"
cmake -S native -B "$BUILD" -DCMAKE_EXPORT_COMPILE_COMMANDS=ON "${ihs_args[@]}" >/dev/null
cmake --build "$BUILD"
ctest --test-dir "$BUILD" --output-on-failure

step "native tests with AddressSanitizer and UndefinedBehaviorSanitizer"
# Any report fails the run; the device-free core only (the plugin needs a
# running ivi-homescreen).
cmake -S native -B "$ASAN_BUILD" -DCMAKE_BUILD_TYPE=Debug \
  -DCMAKE_CXX_FLAGS="-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer" \
  >/dev/null
cmake --build "$ASAN_BUILD"
ASAN_OPTIONS=detect_leaks=1:abort_on_error=1 UBSAN_OPTIONS=print_stacktrace=1 \
  ctest --test-dir "$ASAN_BUILD" --output-on-failure

step "clang-tidy"
mapfile -t tidy_files < <(git ls-files 'native/src/*.cc' 'native/tools/*.cc' \
  'native/test/*.cc')
if [[ -z "${IHS_SOURCE_DIR:-}" ]]; then
  mapfile -t tidy_files < <(printf '%s\n' "${tidy_files[@]}" | grep -v 'native/src/grabber_view.cc')
  echo "grabber_view.cc skipped (set IHS_SOURCE_DIR)"
fi
"$CLANG_TIDY" --quiet -p "$BUILD" "${tidy_files[@]}"

step "cppcheck"
"$CPPCHECK" --enable=warning,performance,portability --platform=unix64 \
  --library=posix --inline-suppr --quiet --std=c++17 \
  --check-level=exhaustive --error-exitcode=1 -I native/src \
  native/src native/tools native/test

step "all checks passed"
