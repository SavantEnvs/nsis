; Installer + uninstaller icon from the fuzz input (icon.cpp load_icon / generate_uninstall_icon_data).
Unicode true
Name "fuzz"
OutFile "/dev/null"
Icon "${IN}"
UninstallIcon "${IN}"
Section
WriteUninstaller "$INSTDIR\u.exe"
SectionEnd
Section Uninstall
SectionEnd
