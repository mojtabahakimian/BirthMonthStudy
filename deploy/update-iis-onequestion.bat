@echo off
REM ==========================================================================
REM  BirthMonthOneQuestion - update the ONE-QUESTION study site on the IIS server.
REM  Same as update-iis.bat, but for the second site, its own folder and pool.
REM  Set CHECKURL below to the real https address of the second site.
REM  Put this file next to BirthMonthStudy.Web.zip on the server
REM  and run it as administrator (right-click > Run as administrator).
REM  It stops the site, replaces the program files, and starts it again.
REM  appsettings.Production.json (key, admin password, DB) is NOT touched.
REM ==========================================================================
setlocal
set SITE=BirthMonthOneQuestion
set POOL=BirthMonthOneQuestion
set TARGET=E:\ASP\BirthMonthOneQuestion
set CHECKURL=https://q.safirblazor.com/api/config
set ZIP=%~dp0BirthMonthStudy.Web.zip
set APPCMD=%windir%\system32\inetsrv\appcmd.exe

net session >nul 2>&1
if errorlevel 1 (
  echo ERROR: run this file as administrator ^(right-click ^> Run as administrator^).
  pause
  exit /b 1
)
if not exist "%ZIP%" (
  echo ERROR: BirthMonthStudy.Web.zip was not found next to this file.
  pause
  exit /b 1
)
if not exist "%TARGET%\appsettings.Production.json" (
  echo ERROR: %TARGET%\appsettings.Production.json is missing. Stopped, nothing changed.
  pause
  exit /b 1
)

echo === 1/3  Stopping site %SITE% ===
"%APPCMD%" stop site /site.name:%SITE%
"%APPCMD%" stop apppool /apppool.name:%POOL% >nul 2>&1
timeout /t 5 /nobreak >nul

echo === 2/3  Replacing program files in %TARGET% ===
powershell -NoProfile -ExecutionPolicy Bypass -Command "Expand-Archive -Path '%ZIP%' -DestinationPath '%TARGET%' -Force"
set EXTRACT_ERR=%errorlevel%

echo === 3/3  Starting site %SITE% ===
"%APPCMD%" start apppool /apppool.name:%POOL% >nul 2>&1
"%APPCMD%" start site /site.name:%SITE%

if not "%EXTRACT_ERR%"=="0" (
  echo.
  echo *** ERROR: files could not be replaced. The site was restarted with the old version. ***
  pause
  exit /b 1
)

echo.
echo === Checking the site ===
powershell -NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12; Start-Sleep 3; try { (Invoke-WebRequest %CHECKURL% -UseBasicParsing -TimeoutSec 30).Content } catch { 'Check failed: ' + $_.Exception.Message }"
echo.
echo DONE. The line above should start with {"isOpen":true and contain "variant":"one"
pause
exit /b 0
