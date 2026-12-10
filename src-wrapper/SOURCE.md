# Source provenance

The wrapper implementation is the C++ source by Stas'M Corp. / Fusix from
[`stascorp/rdpwrap`](https://github.com/stascorp/rdpwrap/tree/a5c64a43319e4e375b391ad42c41504bcb349b4a/src-x86-x64-Fusix),
commit `a5c64a43319e4e375b391ad42c41504bcb349b4a`.
`SOURCE.json` records the original file hashes before changes. The original
Apache-2.0 license and source copyright notices are retained.

Changes made in this fork:

- `RDPWrap.cpp`: scope one-byte packing to the FARJMP instruction structure and
  assert its 6-byte x86 / 12-byte x64 layout. Windows SDK structures use their
  normal alignment. Declare the two service exports with explicit C linkage.
  Add explicit function-pointer-to-address casts for Read/WriteProcessMemory
  accepted by modern compilers. Limit logging to `rdpwrap.txt` beside the DLL
  on a fixed local drive, ignore INI-provided log destinations, and refuse a log
  file that is a reparse point. Bound module-relative filename construction.
  Normalize this modified file to UTF-8/LF.
- `IniFile.cpp`: initialize storage for failed/empty reads, close file handles,
  release arrays correctly, and cap input files at 16 MiB. Support LF/CRLF and a
  UTF-8 BOM, including the last line without a newline. Reject embedded NULs and
  oversized lines/fields before exposing sections; fix trimming, value copies,
  and section initialization. Hex byte arrays reject malformed or oversized
  values rather than silently truncating, and never read past the final digit.
- `IniFile.h`: replace four legacy Microsoft MIDL `length_is` annotations with
  comments; these are not runtime bounds checks or storage fields.
- New `Export.def`: exports the same service entry names and names the library
  `rdpwrap` rather than the original project placeholder `BTREE`.
- New modern `RDPWrap.vcxproj`, build/inspection scripts, and CI configuration.

This is the upstream C++ implementation with the build portability and bounded
input/local logging changes listed above. The public `INI_FILE` API is unchanged.
The legacy `LogFile=\rdpwrap.txt` value now means the same fixed DLL-adjacent
file as `LogFile=rdpwrap.txt`; arbitrary configured destinations are not used.
It does **not** claim to contain unported changes from sebaxakerhtc's distributed
`rdpwrap.dll`. The existing mod's Delphi GUI/installer source is preserved
separately. Compiling those projects does not automatically replace the binary
resources embedded in their `resource.res` files.

Compile and PE/export checks are not an RDP login or concurrent-session test.
The updater in this repository does not automatically deploy these newly built
DLLs to the live TermService installation.
