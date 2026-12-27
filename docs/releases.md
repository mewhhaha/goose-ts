# Releases

Releases are named after TypeScript's version and a counter: 7.1-1, 7.1-2 and so on. Each has the executable for Linux
x86-64 and the `ts-goose` script. It needs a processor with AVX2, which most have since 2013. By mistake, 7.1-1, 7.1-2,
7.1-4 and 7.1-6 to 7.1-8 also need AVX-512.

Do not use 7.1-14. Its processes share one checker, and one of them could use a type before another had finished it, so in
rare cases a check could miss an error. No run has shown this. 7.1-13 and the releases after 7.1-14 do not have the fault.

To make a release, run the conformance tests, then start the `Release` workflow on `main` with the next version. It
builds everything from source with pinned tools and runs the short checks before it publishes.
