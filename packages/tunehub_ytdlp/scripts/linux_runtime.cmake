# Included by the Flutter Linux runner after its target is declared.
find_package(Python3 3.8 REQUIRED COMPONENTS Interpreter)
if(FLUTTER_TARGET_PLATFORM STREQUAL "linux-x64" OR FLUTTER_TARGET_PLATFORM STREQUAL "linux-arm64")
  set(TUNEHUB_RUNTIME_TARGET "${FLUTTER_TARGET_PLATFORM}")
elseif(CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|amd64|AMD64)$")
  set(TUNEHUB_RUNTIME_TARGET "linux-x64")
elseif(CMAKE_SYSTEM_PROCESSOR MATCHES "^(aarch64|arm64)$")
  set(TUNEHUB_RUNTIME_TARGET "linux-arm64")
else()
  message(FATAL_ERROR "Unsupported TuneHub Linux runtime architecture: ${CMAKE_SYSTEM_PROCESSOR}")
endif()
get_filename_component(TUNEHUB_RUNTIME_PACKAGE "${CMAKE_CURRENT_LIST_DIR}/.." ABSOLUTE)
get_filename_component(TUNEHUB_APP_DIR "${TUNEHUB_RUNTIME_PACKAGE}/../../app" ABSOLUTE)
set(TUNEHUB_RUNTIME_DIR "${TUNEHUB_APP_DIR}/build/tunehub-runtime/${TUNEHUB_RUNTIME_TARGET}")
add_custom_target(tunehub_prepare_runtime ALL
  COMMAND "${Python3_EXECUTABLE}" "${TUNEHUB_RUNTIME_PACKAGE}/scripts/prepare_runtime.py"
    --target "${TUNEHUB_RUNTIME_TARGET}" --output "${TUNEHUB_RUNTIME_DIR}"
  BYPRODUCTS "${TUNEHUB_RUNTIME_DIR}/yt-dlp" "${TUNEHUB_RUNTIME_DIR}/deno" "${TUNEHUB_RUNTIME_DIR}/manifest.json"
  VERBATIM
)
add_dependencies(${BINARY_NAME} tunehub_prepare_runtime)
# Called only after the install-time bundle cleanup rule.
function(tunehub_install_runtime)
  install(PROGRAMS "${TUNEHUB_RUNTIME_DIR}/yt-dlp" "${TUNEHUB_RUNTIME_DIR}/deno"
    DESTINATION "${CMAKE_INSTALL_PREFIX}/runtime" COMPONENT Runtime)
  install(FILES "${TUNEHUB_RUNTIME_DIR}/manifest.json"
    DESTINATION "${CMAKE_INSTALL_PREFIX}/runtime" COMPONENT Runtime)
endfunction()
