cmake_minimum_required(VERSION 3.20)
set(CMAKE_OSX_DEPLOYMENT_TARGET "11.0" CACHE STRING "Minimum macOS version")
set(CMAKE_OSX_ARCHITECTURES "arm64;x86_64" CACHE STRING "Universal binary")

project(NppGist VERSION 1.0.0 LANGUAGES CXX OBJCXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_OBJCXX_STANDARD 17)

set(NPP_MACOS_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../../notepad-plus-plus-macos"
    CACHE PATH "Path to the notepad-plus-plus-macos checkout")

add_library(NppGist SHARED
    src/GistCore.mm
    src/GistPlugin.mm
)
set_target_properties(NppGist PROPERTIES
    PREFIX ""
    SUFFIX ".dylib"
)

target_compile_options(NppGist PRIVATE
    $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>
)

target_include_directories(NppGist PRIVATE
    src
    "${NPP_MACOS_ROOT}/src"
    "${NPP_MACOS_ROOT}/scintilla/include"
)

find_library(COCOA_FRAMEWORK Cocoa REQUIRED)
find_library(SECURITY_FRAMEWORK Security REQUIRED)
target_link_libraries(NppGist PRIVATE ${COCOA_FRAMEWORK} ${SECURITY_FRAMEWORK})
target_link_options(NppGist PRIVATE "-Wl,-current_version,${PROJECT_VERSION}")

if(NOT DEFINED NPP_PLUGIN_INSTALL_DIR)
    set(NPP_PLUGIN_INSTALL_DIR
        "$ENV{HOME}/Library/Application Support/Nextpad++/plugins/NppGist")
endif()
install(TARGETS NppGist DESTINATION "${NPP_PLUGIN_INSTALL_DIR}")
install(FILES resources/gist.png resources/gist_dark.png LICENSE
        DESTINATION "${NPP_PLUGIN_INSTALL_DIR}")

# Offline harness (loopback stub server; native arch only)
add_executable(gist_harness tests/gist_harness.mm src/GistCore.mm)
target_include_directories(gist_harness PRIVATE src)
target_compile_options(gist_harness PRIVATE -fobjc-arc)
target_link_libraries(gist_harness PRIVATE ${COCOA_FRAMEWORK} ${SECURITY_FRAMEWORK})
enable_testing()
add_test(NAME gistcore COMMAND gist_harness)
