; The fuzz input is plugin DLL ${DIR}/pd/fz.dll: its export table is scanned (Plugins.cpp).
Unicode true
Name "fuzz"
OutFile "/dev/null"
!addplugindir "${DIR}/pd"
Section
fz::Exec "a"
SectionEnd
