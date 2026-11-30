import 'dart:io';

/// Skip reason for tests that validate parsers against real school data, which is intentionally
/// kept out of the repository (it is git-ignored). They still run for anyone who has the files.
String? skipWithoutSampleData(String path) =>
    FileSystemEntity.typeSync(path) == FileSystemEntityType.notFound
    ? 'Needs local sample data at "$path", which is not committed to the repository.'
    : null;
