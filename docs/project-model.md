# Projects in the Hylo language server

A project is one `hylo-project.json` manifest, written by a build system to list the
modules of a build. The server reads nothing else about a build. Documents in no
project are analyzed alone, on the standard library bundled with the server.

## Manifest, schema version 1

[`hylo-project.schema.json`](hylo-project.schema.json) is the JSON schema. Example:

```json
{
  "schemaVersion": 1,
  "target": "x86_64-unknown-linux-gnu",
  "modules": [
    { "name": "Lib", "originTarget": "lib", "sourceRoot": "lib" },
    { "name": "App", "imports": ["Lib"], "sources": ["app/main.hylo"] }
  ]
}
```

- `schemaVersion` (required): `1`. A manifest of another version is rejected.
- `target`: the target triple, absent meaning the compiler's default.
- `modules` (required): for each module, its `name` (required, non-empty), its
  `originTarget` (unique when present, used in messages), the names of the modules
  it `imports` directly, its `sources`, and its `sourceRoot`.

The server reports problems as diagnostics of the manifest: errors for an
unreadable or invalid manifest, an empty name, a repeated `originTarget`, several
modules named `Hylo`, and an unknown, ambiguous (several modules of that name), or
cyclic import; warnings for modules sharing sources or overlapping source roots;
information for fields it ignores. The schema is strict, to catch typos in
hand-written manifests, whereas the server ignores unknown fields so that a build
system may write more.

## Membership

Membership is lexical: relative paths resolve from the manifest's directory, `.` and
`..` are resolved without the file system, and symbolic links are not followed.
A file is a member of a module if the module lists it in `sources` or if it is a
`.hylo` file under the module's `sourceRoot`. When several modules of one manifest
claim a file, the first module listing it in `sources` wins, `sources` wins over
`sourceRoot`, and the deepest `sourceRoot` wins over the others. A new file under a
`sourceRoot` joins its module as soon as it is opened or reported created.

A module that imports an unknown, ambiguous, or cyclic module, directly or not, is
excluded: its documents report the manifest's errors and their parse errors.

## Standard library

A project with exactly one module named `Hylo` uses it as its standard library:
every other module imports it implicitly, and it and the modules it imports do not.
Several modules named `Hylo` are excluded. Otherwise the server uses its own
standard library, which may differ from the one of the build's toolchain.
Declarations of the server's standard library cannot be renamed.

## Discovery

When the client initializes, the server scans each workspace folder at any depth,
skipping `.git` and `node_modules`, for `hylo-project.json` files. Manifests outside
every folder, such as those of out-of-tree build directories, are listed by URI in
the `projectManifests` initialization option. The `preferredManifests` option is
described below. Both options can be replaced later by
`workspace/didChangeConfiguration`, at the top level of its settings or in their
`hylo` section. Folders added or removed by `workspace/didChangeWorkspaceFolders` are
scanned again.

Projects then follow `workspace/didChangeWatchedFiles`. The native server registers
watchers for `**/*.hylo`, `**/hylo-project.json`, and each out-of-tree manifest, if
the client supports dynamic registration, and replaces that registration when the
out-of-tree manifests or the folders change. A created or changed manifest adds or
replaces its project; a deleted one removes it. A manifest that stops decoding keeps
its last project, so that its documents are not analyzed alone while it is being
edited. An open manifest is validated from its buffer, but its project changes only
when its file does.

A client that does not watch files sees manifests and closed sources as they were at
initialization, plus its open documents. The WebAssembly server has no file system:
it reads the last text the client sent for each file, which remains after the file
is closed until the client reports it deleted.

## Primary project

A document listed by several manifests is a member of each project. A submodule
checked out under its parent is typical: the parent's manifest lists it and so does
its own. The document's primary project, which answers hover, definition,
completion, highlights, symbols, and semantic tokens, is the one whose manifest's
directory shares the most leading path components with the document.

Manifests equally near a document are alternative configurations of one build, like
`build/Debug/` and `build/Release/`. They are ordered by the first of the
`preferredManifests` path patterns (`*`, `**`, `?`) matching the manifest's path,
then by the latest modification, then by path.

## Programs

A document of module `M` is analyzed in the program of `M` and the modules it
imports, transitively, each typed before the modules importing it. Open documents
take the place of their files. Typed programs are cached by the inputs of their
modules: each module's name, the target, the standard library in use, the text of
its sources, and the inputs of its imports. Equal inputs therefore share analysis,
across projects too. The cache keeps the 8 most recently used programs.

## Diagnostics

Diagnostics are pulled only (`textDocument/diagnostic` and `workspace/diagnostic`);
nothing is pushed. A document reports the union of its module's diagnostics in each
of its distinct roots: one project per nearness, the primary among those equally
near. Duplicates are removed, and when the module has several variants (different
inputs), each diagnostic names in `source` the manifest of the first project
reporting it. The result identifier hashes the inputs, so an unchanged pull is
answered without typing.

A workspace pull reports every manifest and the sources of the projects that are
primary for an open document, and no diagnostics for a closed file it reported
before but no longer covers, so that the client clears them. After watched-file,
folder and configuration changes the server asks the client to pull diagnostics and
semantic tokens again (`workspace/diagnostic/refresh`,
`workspace/semanticTokens/refresh`); after opening, editing, or closing a document
that other open documents depend on, semantic tokens only.

## References and rename

References and rename on a document of module `M` search, in every project of which
the document is a member, the program of each root depending on `M`: a module whose
program contains `M` and that is in the program of no other module. Each location
is reported once, so no two edits of a rename overlap.

## Limitations

- `imports` lists direct imports, but a module's program contains its transitive
  imports, so the server accepts an `import` of a module that only a dependency
  imports, which the build rejects.
- One file under two spellings (a symbolic link, a different case) is two documents,
  of which only the one under the manifest's paths is a member.
- Unreadable sources are left out of their module, with a log message only.

See [upstream-dependencies.md](upstream-dependencies.md) for the upstream `hylo-new` and Swift dependency PRs this branch relies on.
