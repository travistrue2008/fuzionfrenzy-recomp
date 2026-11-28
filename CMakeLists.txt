# Fuzion Frenzy (original Xbox, USA), statically recompiled

cmake_minimum_required(VERSION 3.25)
project(FuzionFrenzy LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# the SDK: sdk/ here, a checkout beside this repository, else downloaded
if(EXISTS ${CMAKE_CURRENT_SOURCE_DIR}/sdk/cmake/XbeRecomp.cmake)
    set(SDK ${CMAKE_CURRENT_SOURCE_DIR}/sdk)
elseif(EXISTS ${CMAKE_CURRENT_SOURCE_DIR}/../XboxXBERecomp/cmake/XbeRecomp.cmake)
    set(SDK ${CMAKE_CURRENT_SOURCE_DIR}/../XboxXBERecomp)
else()
    include(FetchContent)
    FetchContent_Declare(xbe_sdk GIT_REPOSITORY https://github.com/TGP482/XboxXBERecomp.git GIT_TAG main)
    FetchContent_MakeAvailable(xbe_sdk)
    set(SDK ${xbe_sdk_SOURCE_DIR})
endif()
# host-tools preset: xbe_recomp and xbe_symbols alone, built for this machine. A cross build
# (windows-cross) runs xbe_recomp during the build and takes it from there (XBE_HOST_TOOLS_DIR).
option(XBE_HOST_TOOLS_ONLY "build only the SDK's host tools, not the game" OFF)
if(XBE_HOST_TOOLS_ONLY)
    include(${SDK}/cmake/XbeTools.cmake)
    return()
endif()
# Apple .app with the game bundled (XBE_BUNDLE_ASSETS): XDemos is reached only by relaunching into XDemos.xbe,
# which Apple builds cannot do; debugLog.txt and _T_E_S_T.___ are files the game writes to D: itself, never
# disc content (a development assets folder may hold them from a run where D: was writable)
set(XBE_BUNDLE_EXCLUDE "XDemos;debugLog.txt;_T_E_S_T.___" CACHE STRING "Apple .app: top-level game entries not to bundle")
# app icons, made by tools/make_icon.py. Windows (icons/FuzionFrenzy.ico as XBE_WINDOWS_ICON) stays off until
# a Windows build has been checked with it: nothing on the macOS or Linux machines can build the resource.
set(XBE_APPLE_ICON ${CMAKE_CURRENT_SOURCE_DIR}/icons/FuzionFrenzy.icns CACHE FILEPATH "Apple .app: the .icns icon")
set(XBE_WINDOW_ICON_PNG ${CMAKE_CURRENT_SOURCE_DIR}/icons/FuzionFrenzy-256.png CACHE FILEPATH "Linux: the window icon")
include(${SDK}/cmake/XbeRecomp.cmake)

file(GLOB XBE_HOST_SOURCES CONFIGURE_DEPENDS src/*/*.cpp)
list(FILTER XBE_HOST_SOURCES EXCLUDE REGEX "/src/game/")

# partitions as xbe_symbols wrote them into config/game.toml
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS config/game.toml)
if(EXISTS ${CMAKE_CURRENT_SOURCE_DIR}/config/game.toml)
    file(STRINGS config/game.toml GAME_PARTITIONS REGEX "^partitions *=")
    string(REGEX MATCH "[0-9]+" GAME_PARTITIONS "${GAME_PARTITIONS}")
endif()
# no config yet: build.bat writes it with xbe_symbols, the change reconfigures
if(NOT GAME_PARTITIONS)
    set(GAME_PARTITIONS 8)
endif()

# target name = GAME_EXE in build.bat and release.bat, xbe = GAME_XBE; add_xbe_image reads
# assets/default.xbe and config/game.toml, and adds src/game/*.cpp to this image alone
add_xbe_image(FuzionFrenzy default.xbe game.toml ${GAME_PARTITIONS} game)
