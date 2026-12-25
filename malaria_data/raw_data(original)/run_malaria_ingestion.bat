@echo off 
echo ===================================================
echo STARTING MALARIA DATA PIPELINE INGESTION LOOP
echo ======================================================

:: Step 1: Install or verify missing dependencies from the requirements file
echo Checking and installing project dependencies...
"C:\Python314\python.exe" -m pip install -r "D:\Data Analyst\MALARIA ANALYTICS\FULL PROJECT\malaria_data\raw_data(original)\requirements.txt"

echo -----------------------------------------------------------------

:: Step 2: Execute the core python data pipeline
:: Run the script using the system's global Python execution wrapper
echo Executing Python data ingestion script.......
"C:\Python314\python.exe" "D:\Data Analyst\MALARIA ANALYTICS\FULL PROJECT\malaria_data\raw_data(original)\python_ingestion.py"


echo ========================================================================
echo   INGESTION PROCESS COMPLETE 
echo ==========================================================================