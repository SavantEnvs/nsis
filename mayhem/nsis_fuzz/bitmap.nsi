; The fuzz input is a bitmap checked and added as a PE resource (util.cpp update_bitmap, ResourceEditor).
Unicode true
Name "fuzz"
OutFile "/dev/null"
CheckBitmap "${IN}"
PEAddResource "${IN}" "#2" "#7" 1033
Section
SectionEnd
