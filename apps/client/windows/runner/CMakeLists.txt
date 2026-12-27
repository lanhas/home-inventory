cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

# Keep the WebView2 SDK in the build tree. The statically linked loader uses
# Microsoft's installed Evergreen Runtime, so updates add no DLL dependency.
set(WV2_VERSION "1.0.4443.33")
set(WV2_ROOT "${CMAKE_CURRENT_BINARY_DIR}/webview2-${WV2_VERSION}")
set(WV2_ARCHIVE "${WV2_ROOT}/sdk.zip")
file(MAKE_DIRECTORY "${WV2_ROOT}")
file(DOWNLOAD
  "https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/${WV2_VERSION}/microsoft.web.webview2.${WV2_VERSION}.nupkg"
  "${WV2_ARCHIVE}"
  EXPECTED_HASH SHA256=a570cb0767db31c525040c4f889aa32cedbd71ff92d5fc2e0e98b85f9530d44b
  TIMEOUT 180 TLS_VERIFY ON)
execute_process(COMMAND "${CMAKE_COMMAND}" -E tar xf "${WV2_ARCHIVE}"
  "build/native/include/WebView2.h" "build/native/x64/WebView2LoaderStatic.lib"
  "LICENSE.txt" "NOTICE.txt"
  WORKING_DIRECTORY "${WV2_ROOT}" RESULT_VARIABLE WV2_EXTRACT)
if(NOT WV2_EXTRACT EQUAL 0)
  message(FATAL_ERROR "Failed to extract the WebView2 SDK")
endif()
set(WV2_LICENSE "${WV2_ROOT}/LICENSE.txt" PARENT_SCOPE)
set(WV2_NOTICE "${WV2_ROOT}/NOTICE.txt" PARENT_SCOPE)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME} WIN32
  "flutter_window.cpp"
  "web_host.cpp"
  "main.cpp"
  "utils.cpp"
  "win32_window.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})
target_compile_options(${BINARY_NAME} PRIVATE /utf-8)

# Add preprocessor definitions for the build version.
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")

# Disable Windows macros that collide with C++ standard library functions.
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
target_link_libraries(${BINARY_NAME} PRIVATE "dwmapi.lib")
target_include_directories(${BINARY_NAME} SYSTEM PRIVATE "${WV2_ROOT}/build/native/include")
target_link_libraries(${BINARY_NAME} PRIVATE
  "${WV2_ROOT}/build/native/x64/WebView2LoaderStatic.lib"
  "version.lib" "shlwapi.lib" "ole32.lib" "shell32.lib")
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)
