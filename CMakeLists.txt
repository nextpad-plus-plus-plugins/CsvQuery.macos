cmake_minimum_required(VERSION 3.20)
project(CsvQuery VERSION 1.0.0 LANGUAGES CXX OBJCXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_OBJCXX_STANDARD 17)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_OSX_DEPLOYMENT_TARGET "11.0")
set(CMAKE_OSX_ARCHITECTURES "arm64;x86_64")

set(NPP_MACOS_DIR "${CMAKE_SOURCE_DIR}/../../notepad-plus-plus-macos")
set(SCINTILLA_INCLUDE "${NPP_MACOS_DIR}/scintilla/include")
set(NPP_PLUGIN_INCLUDE "${NPP_MACOS_DIR}/src")

add_library(CsvQuery SHARED
    src/PluginEntry.mm
    src/QueryPanel.mm
    src/CqDialogs.mm
    src/CqSettings.mm
    src/XmlSettingsMac.mm
    src/engine/CsvEngine.cpp
    src/engine/CsvAnalyzer.cpp
    src/engine/ColumnAnalyzer.cpp
    src/engine/SqliteStorage.cpp
)
target_include_directories(CsvQuery PRIVATE
    ${NPP_PLUGIN_INCLUDE}
    ${SCINTILLA_INCLUDE}
    src
    src/engine)
target_link_libraries(CsvQuery PRIVATE
    "-framework Cocoa"
    sqlite3)
target_compile_options(CsvQuery PRIVATE $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>)
set_target_properties(CsvQuery PROPERTIES PREFIX "" SUFFIX ".dylib")
# Stamp version into the dylib Mach-O current_version (Plugins Admin reads it).
target_link_options(CsvQuery PRIVATE "-Wl,-current_version,${PROJECT_VERSION}")
set(PLUGIN_INSTALL_DIR "$ENV{HOME}/Library/Application Support/Nextpad++/plugins/CsvQuery")
install(TARGETS CsvQuery DESTINATION "${PLUGIN_INSTALL_DIR}")
# Toolbar icon pair — NPPN_TBMODIFICATION passes "toolbar.png"; the host loads
# it (and toolbar_dark.png in dark mode) from the plugin's install folder.
install(FILES "${CMAKE_SOURCE_DIR}/assets/toolbar.png"
              "${CMAKE_SOURCE_DIR}/assets/toolbar_dark.png"
        DESTINATION "${PLUGIN_INSTALL_DIR}")

# Engine unit tests (host-arch only, not part of the plugin)
add_executable(engine_test EXCLUDE_FROM_ALL
    test/engine_test.cpp
    src/engine/CsvEngine.cpp
    src/engine/CsvAnalyzer.cpp
    src/engine/ColumnAnalyzer.cpp
    src/engine/SqliteStorage.cpp)
target_include_directories(engine_test PRIVATE src/engine)
target_link_libraries(engine_test PRIVATE sqlite3)
