# Included after the Flutter Windows runner and install prefix are defined.
find_package(Python3 3.8 REQUIRED COMPONENTS Interpreter)
# Prefer the actual Visual Studio target, not the build host architecture.
if(CMAKE_VS_PLATFORM_NAME STREQUAL "x64")
  set(TUNEHUB_RUNTIME_TARGET "windows-x64")
elseif(CMAKE_VS_PLATFORM_NAME STREQUAL "ARM64")
  set(TUNEHUB_RUNTIME_TARGET "windows-arm64")
else()
  message(FATAL_ERROR "Unsupported TuneHub Windows runtime architecture: ${CMAKE_VS_PLATFORM_NAME}")
endif()
get_filename_component(TUNEHUB_RUNTIME_PACKAGE "${CMAKE_CURRENT_LIST_DIR}/.." ABSOLUTE)
get_filename_component(TUNEHUB_APP_DIR "${TUNEHUB_RUNTIME_PACKAGE}/../../app" ABSOLUTE)
set(TUNEHUB_RUNTIME_DIR "${TUNEHUB_APP_DIR}/build/tunehub-runtime/${TUNEHUB_RUNTIME_TARGET}")
add_custom_target(tunehub_prepare_runtime ALL
  COMMAND "${Python3_EXECUTABLE}" "${TUNEHUB_RUNTIME_PACKAGE}/scripts/prepare_runtime.py"
    --target "${TUNEHUB_RUNTIME_TARGET}" --output "${TUNEHUB_RUNTIME_DIR}"
  BYPRODUCTS "${TUNEHUB_RUNTIME_DIR}/deno.exe" "${TUNEHUB_RUNTIME_DIR}/manifest.json"
  VERBATIM
)
add_dependencies(${BINARY_NAME} tunehub_prepare_runtime)
# Remove the managed installed runtime first, including stale DLLs/one-file exe.
install(CODE "file(REMOVE_RECURSE \"${CMAKE_INSTALL_PREFIX}/runtime\")" COMPONENT Runtime)
install(DIRECTORY "${TUNEHUB_RUNTIME_DIR}/yt-dlp"
  DESTINATION "${CMAKE_INSTALL_PREFIX}/runtime" COMPONENT Runtime)
install(FILES "${TUNEHUB_RUNTIME_DIR}/deno.exe" "${TUNEHUB_RUNTIME_DIR}/manifest.json"
  DESTINATION "${CMAKE_INSTALL_PREFIX}/runtime" COMPONENT Runtime)
