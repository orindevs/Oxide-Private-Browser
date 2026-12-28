@echo off
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\Common7\Tools\VsDevCmd.bat" -arch=x64 -host_arch=x64 >nul
echo CL_PATH:
where cl
cl 2>&1 | findstr /C:"Microsoft (R) C/C++"
echo FXC_PATH:
where fxc
fxc /? 2>&1 | findstr /C:"Microsoft (R) Direct3D Shader Compiler"
echo LINK:
where link
echo WindowsSDKVersion=%WindowsSDKVersion%
echo VCToolsVersion=%VCToolsVersion%
mkdir C:\oxide-build\smoke 2>nul
echo int main(){return 42;} > C:\oxide-build\smoke\hello.cpp
cl /nologo /EHsc C:\oxide-build\smoke\hello.cpp /Fe:C:\oxide-build\smoke\hello.exe && C:\oxide-build\smoke\hello.exe & echo hello_exit=%ERRORLEVEL%
