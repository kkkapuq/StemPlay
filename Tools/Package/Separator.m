// Embed the local CPython library without importing site, user packages,
// the working directory or any path from the build Mac.
#import <Foundation/Foundation.h>
#include <Python.h>

static void check(PyStatus status) {
    if (PyStatus_Exception(status)) Py_ExitStatusException(status);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 3) return 64;
        // Finder may supply no locale. Decode paths and codesign output as UTF-8.
        PyPreConfig preconfig;
        PyPreConfig_InitIsolatedConfig(&preconfig);
        preconfig.utf8_mode = 1;
        check(Py_PreInitialize(&preconfig));
        NSString *helper = NSProcessInfo.processInfo.arguments.firstObject;
        NSString *contents = helper.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
        NSString *resources = [contents stringByAppendingPathComponent:@"Resources"];
        NSString *stdlib = [resources stringByAppendingPathComponent:@"Python"];
        NSString *script = [resources stringByAppendingPathComponent:@"separate.py"];
        PyConfig config;
        PyConfig_InitIsolatedConfig(&config);
        config.write_bytecode = 0;
        config.site_import = 0;
        config.parse_argv = 0;
        config.module_search_paths_set = 1;
        check(PyConfig_SetBytesString(&config, &config.home, stdlib.fileSystemRepresentation));
        check(PyConfig_SetBytesString(&config, &config.executable, helper.fileSystemRepresentation));
        check(PyConfig_SetBytesString(&config, &config.run_filename, script.fileSystemRepresentation));
        char *args[] = {(char *)script.fileSystemRepresentation, argv[1], argv[2]};
        check(PyConfig_SetBytesArgv(&config, 3, args));
        for (NSString *dir in @[@"", @"lib-dynload", @"site-packages"]) {
            NSString *path = [stdlib stringByAppendingPathComponent:dir];
            wchar_t *wide = Py_DecodeLocale(path.fileSystemRepresentation, NULL);
            if (!wide) return 1;
            check(PyWideStringList_Append(&config.module_search_paths, wide));
            PyMem_RawFree(wide);
        }
        check(Py_InitializeFromConfig(&config));
        PyConfig_Clear(&config);
        return Py_RunMain();
    }
}
