; The fuzz input is text: license data, !define /file and !searchparse /file (utf.cpp, NIStream).
Unicode true
Name "fuzz"
OutFile "/dev/null"
!define /file FZ_TEXT "${IN}"
!searchparse /noerrors /file "${IN}" "a" FZ_A "b" FZ_B
Page license
Page instfiles
LicenseData "${IN}"
Section
SectionEnd
