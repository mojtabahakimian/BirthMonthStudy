@echo off
REM ==========================================================================
REM  BirthMonthStudy - build a release for the IIS server.
REM  Run on the developer PC (double-click). It:
REM    1. pulls the latest changes from GitHub (main)
REM    2. publishes a Release build
REM    3. zips it to publish\BirthMonthStudy.Web.zip
REM    4. copies the DB script and update-iis.bat next to the zip
REM  Then copy the files in the "publish" folder to the server and run
REM  update-iis.bat there as administrator.
REM ==========================================================================
setlocal
cd /d "%~dp0.."

echo.
echo === 1/4  Pulling latest changes from GitHub ===
for /f %%i in ('git rev-parse HEAD') do set OLDHEAD=%%i
git pull --ff-only origin main
if errorlevel 1 (
  echo.
  echo ERROR: git pull failed. You probably have local changes that conflict.
  echo        Run "git status" to see them.
  goto :fail
)
for /f "delims=" %%i in ('git log -1 --format^="%%h %%s"') do echo Now at: %%i

echo.
echo === 2/4  Publishing Release build ===
if exist publish\BirthMonthStudy.Web rmdir /s /q publish\BirthMonthStudy.Web
dotnet publish src\BirthMonthStudy.Web -c Release -o publish\BirthMonthStudy.Web -nologo -v q
if errorlevel 1 goto :fail
del /q publish\BirthMonthStudy.Web\appsettings.Development.json 2>nul
if exist publish\BirthMonthStudy.Web\appsettings.Production.json (
  echo ERROR: appsettings.Production.json ended up in the package. It must never be shipped.
  goto :fail
)

echo.
echo === 3/4  Creating zip ===
if exist publish\BirthMonthStudy.Web.zip del /q publish\BirthMonthStudy.Web.zip
powershell -NoProfile -ExecutionPolicy Bypass -Command "Compress-Archive -Path 'publish\BirthMonthStudy.Web\*' -DestinationPath 'publish\BirthMonthStudy.Web.zip' -Force"
if errorlevel 1 goto :fail

echo.
echo === 4/4  Copying DB script and server updater ===
copy /y database\BirthMonthStudy.sql publish\BirthMonthStudy.sql >nul
copy /y deploy\update-iis.bat publish\update-iis.bat >nul
copy /y database\BirthMonthOneQuestion.sql publish\BirthMonthOneQuestion.sql >nul
copy /y database\ResetTestData-OneQuestion.sql publish\ResetTestData-OneQuestion.sql >nul
copy /y deploy\update-iis-onequestion.bat publish\update-iis-onequestion.bat >nul

echo.
echo ==========================================================================
echo  DONE. Files are in: %CD%\publish
echo    BirthMonthStudy.Web.zip   - the website
echo    update-iis.bat            - run this on the IIS server (as administrator)
echo    BirthMonthStudy.sql       - questions/database script for SSMS on maindb
echo    update-iis-onequestion.bat, BirthMonthOneQuestion.sql - same, for the one-question site
echo.
git diff --quiet %OLDHEAD% HEAD -- database/BirthMonthStudy.sql
if errorlevel 1 (
  echo  NOTE: the database script CHANGED in this pull.
  echo        Also run BirthMonthStudy.sql in SSMS on maindb after updating the site.
) else (
  echo  The database script did not change in this pull.
)
echo ==========================================================================
explorer publish
pause
exit /b 0

:fail
echo.
echo *** FAILED - nothing was changed on the server. ***
pause
exit /b 1
