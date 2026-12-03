/* Copyright (C) 2026 by Posit Software, PBC
 * Licensed under the GNU Affero General Public License, version 3. */
#import "ServerLibrary.h"

static NSString *shellQuote(NSString *value)
{
   return [NSString stringWithFormat:@"'%@'", [value stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
}

static BOOL matches(NSString *value, NSString *expression)
{
   NSRegularExpression *pattern = [NSRegularExpression regularExpressionWithPattern:expression options:0 error:nil];
   return [pattern numberOfMatchesInString:value options:0 range:NSMakeRange(0, value.length)] == 1;
}

NSString *RStudioSharedLibraryCommands(NSString *source, NSString *operation,
                                      NSString *username, NSString *value,
                                      NSString **error)
{
   NSString *problem = nil;
   NSString *library = nil;
   BOOL needsLibrary = [@[@"grant", @"revoke", @"r-example"] containsObject:operation];
   if (needsLibrary && [source isEqualToString:@"homebrew"])
   {
      if (!matches(value, @"\\A[0-9]+\\.[0-9]+\\z"))
         problem = @"Enter the R major.minor version, for example 4.6.";
      else
         library = [NSString stringWithFormat:@"/opt/homebrew/lib/R/%@/site-library", value];
   }
   else if (needsLibrary && [source isEqualToString:@"conda"])
   {
      if (!value.isAbsolutePath || [value isEqualToString:@"/"] ||
          [value rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound ||
          [value.pathComponents containsObject:@".."] || [value.pathComponents containsObject:@"."])
         problem = @"Enter an absolute Conda environment path without control characters, . or ...";
      else
         library = [value stringByAppendingPathComponent:@"lib/R/library"];
   }
   else if (needsLibrary)
      problem = @"Choose Homebrew or Conda.";

   NSArray *operations = @[@"create-group", @"add-user", @"remove-user", @"grant", @"revoke", @"r-example"];
   if (![operations containsObject:operation])
      problem = @"Choose a supported sharing operation.";
   if (([operation isEqualToString:@"add-user"] || [operation isEqualToString:@"remove-user"]) &&
       (!matches(username, @"^[a-z][a-z0-9_]{0,30}$") ||
        [username rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound))
      problem = @"Enter a lowercase account name beginning with a letter (maximum 31 characters).";
   if (problem)
   {
      if (error) *error = problem;
      return nil;
   }

   if ([operation isEqualToString:@"create-group"])
      return @"# Run in your own Terminal. Creating a supplementary group does not\n"
              "# enroll users, change their primary groups or enable library sharing.\n"
              "if /usr/bin/dscl /Local/Default -read /Groups/rstudio >/dev/null 2>&1; then\n"
              "  /usr/bin/dscl /Local/Default -read /Groups/rstudio\n"
              "else\n"
              "  sudo /usr/sbin/dseditgroup -o create -r 'RStudio shared R library users' rstudio\n"
              "fi\n";
   if ([operation isEqualToString:@"add-user"] || [operation isEqualToString:@"remove-user"])
      return [NSString stringWithFormat:
         @"# The rstudio group must already exist. Primary group and hidden status\n"
          "# are preserved. Quit the user's R session and reconnect afterwards.\n"
          "sudo /usr/sbin/dseditgroup -o edit %@ %@ -t user rstudio\n"
          "/usr/sbin/dseditgroup -o checkmember -m %@ rstudio\n",
          [operation isEqualToString:@"add-user"] ? @"-a" : @"-d",
          shellQuote(username), shellQuote(username)];
   if ([operation isEqualToString:@"r-example"])
   {
      NSString *rPath = [library stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
      rPath = [rPath stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
      return [NSString stringWithFormat:
         @"# R code: run inside the user's R session after granting group access.\n"
          "# .libPaths()[1] is the default installation destination.\n"
          "shared <- \"%@\"\n"
          "if (dir.exists(shared) && file.access(shared, 2L) == 0L) {\n"
          "  .libPaths(c(shared, .libPaths()))\n"
          "}\n"
          ".libPaths()\n\n"
          "# Install to the shared library explicitly:\n"
          "install.packages(\"PACKAGE_NAME\", lib = shared)\n\n"
          "# To choose shared installs by default in future sessions,\n"
          "# put the guarded .libPaths() block above in your own ~/.Rprofile.\n"
          "# User/project profiles and renv can choose other library paths.\n", rPath];
   }

   NSString *directoryACL = @"group:rstudio allow list,search,read,write,append,execute,delete_child,readattr,writeattr,readextattr,writeextattr,readsecurity,file_inherit,directory_inherit";
   NSString *fileACL = @"group:rstudio allow read,write,append,execute,readattr,writeattr,readextattr,writeextattr,readsecurity";
   BOOL grant = [operation isEqualToString:@"grant"];
   return [NSString stringWithFormat:
      @"# Run in your own Terminal after creating the rstudio group.\n"
       "# Review the path. Only this R package library is affected.\n"
       "# Members can change shared packages; use a mutually trusted group.\n"
       "LIB=%@\n"
       "/usr/bin/dscl /Local/Default -read /Groups/rstudio >/dev/null || exit 1\n"
       "[ -d \"$LIB\" ] && [ ! -L \"$LIB\" ] || { echo 'Expected an existing, non-symlink package library'; exit 1; }\n"
       "/bin/ls -lde \"$LIB\"\n"
       "# find -P does not follow symlinks into other directories.\n"
       "sudo /usr/bin/find -P \"$LIB\" -type d -exec /bin/chmod %@ %@ {} +\n"
       "sudo /usr/bin/find -P \"$LIB\" -type f -exec /bin/chmod %@ %@ {} +\n"
       "/bin/ls -lde \"$LIB\"\n\n"
       "%@",
       shellQuote(library), grant ? @"+a" : @"-a", shellQuote(directoryACL),
       grant ? @"+a" : @"-a", shellQuote(fileACL),
       grant
          ? @"# Directory ACLs are inherited by new packages, including when umask is 077.\n# RStudio leaves R_LIBS_USER unset; R chooses its default library.\n# R uses this library when writable, otherwise its home library.\n"
          : @"# This removes the listed rstudio group grants, including inherited entries.\n# Existing ownership and other ACLs are preserved. Package owners may still\n# modify their own files. Missing entries may produce a 'not found' message.\n"];
}
