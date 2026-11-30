; The fuzz input is a PE/TLB whose version information is read (BinInterop.cpp).
Unicode true
Name "fuzz"
OutFile "/dev/null"
!getdllversion /noerrors "${IN}" V_
!getdllversion /noerrors /productversion "${IN}" P_
!getdllversion /noerrors /packed "${IN}" K_
!gettlbversion /noerrors "${IN}" T_
Section
SectionEnd
