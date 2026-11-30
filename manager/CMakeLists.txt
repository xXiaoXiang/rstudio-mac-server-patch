cmake_minimum_required(VERSION 3.25)
file(STRINGS "${CMAKE_CURRENT_SOURCE_DIR}/VERSION" RSTUDIO_MANAGER_VERSION LIMIT_COUNT 1)
project(RStudioServerManager VERSION ${RSTUDIO_MANAGER_VERSION} LANGUAGES OBJC)
if(NOT APPLE)
   message(FATAL_ERROR "The native Manager requires macOS.")
endif()
find_library(COCOA_FRAMEWORK Cocoa REQUIRED)
find_library(SERVICE_MANAGEMENT_FRAMEWORK ServiceManagement REQUIRED)
add_executable(rstudio-server-manager MACOSX_BUNDLE
   src/ServerApp.m src/ServerAdmin.m src/ServerEnvironment.m src/ServerLibrary.m src/ServerPaths.m)
set_target_properties(rstudio-server-manager PROPERTIES
   OUTPUT_NAME RStudioServerManager
   MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/src/Info.plist.in")
target_compile_options(rstudio-server-manager PRIVATE -fobjc-arc)
target_link_libraries(rstudio-server-manager "${COCOA_FRAMEWORK}" "${SERVICE_MANAGEMENT_FRAMEWORK}")
install(TARGETS rstudio-server-manager BUNDLE DESTINATION .)
install(PROGRAMS helpers/rstudio-server-users helpers/rstudio-server-conda helpers/rsession-conda
   DESTINATION RStudioServerManager.app/Contents/Resources/app/bin)
install(FILES ../COPYING DESTINATION RStudioServerManager.app/Contents/Resources)
