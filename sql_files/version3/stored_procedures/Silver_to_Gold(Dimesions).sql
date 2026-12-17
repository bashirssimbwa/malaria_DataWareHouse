USE [MLanding1]
GO
/****** Object:  StoredProcedure [dbo].[SP_ELT_stage2_silver_to_gold_dimensions]    Script Date: 2026/12/16 16:25:20 ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
/****** Object:  StoredProcedure [dbo].[SP_ETL_Stage2_Sync_Dimensions]    Script Date: 2026/09/25 20:57:39 ******/
ALTER PROCEDURE [dbo].[SP_ELT_stage2_silver_to_gold_dimensions]
    @BatchID UNIQUEIDENTIFIER
AS
BEGIN
    SET NOCOUNT ON;

    INSERT INTO audit.silver_to_gold_dimensions (BatchID, TaskName, SourceTable, TargetTable, [status], StartTime)
    VALUES (@BatchID, 'siver_to_gold(dimensions)','stage_Malaria','dimensional tables', 'RUNNING', GETDATE());
    -- Enforce ACID compliance during execution flights
    BEGIN TRANSACTION;
    BEGIN TRY

       
        -- 1.  Date Insert

        INSERT INTO gold.DimDate (DateKey, FullDate, [Year], [Quarter], [Month], [MonthName], YearMonth)
        SELECT DISTINCT
            [Year] * 10000 + [Month] * 100 + 1 AS DateKey,
            DATEFROMPARTS(Year, Month, 1) AS FullDate,
            [Year],
            DATEPART(QUARTER, DATEFROMPARTS(Year, Month, 1)) AS Quarter,
            [Month],
            DATENAME(MONTH, DATEFROMPARTS(Year, Month, 1)) AS MonthName,
            CONCAT(Year, '_', RIGHT('0' + CAST(Month AS VARCHAR), 2)) AS YearMonth
        FROM stage.Stg_Malaria_Permanent
        WHERE BatchID = @BatchID
          AND ([Year] * 10000 + [Month] * 100 + 1) NOT IN (SELECT DateKey FROM gold.DimDate);



        -- 2. Gender Data Insert
 
        INSERT INTO gold.DimGender (Gender)
        SELECT DISTINCT Gender 
        FROM stage.Stg_Malaria_Permanent
        WHERE BatchID = @BatchID 
          AND Gender NOT IN (SELECT Gender FROM gold.DimGender);
 
        -- 3. AgeGroup data insert

        INSERT INTO gold.DimAgeGroup (AgeGroup)
        SELECT DISTINCT AgeGroup
        FROM stage.Stg_Malaria_Permanent
        WHERE BatchID = @BatchID 
          AND AgeGroup IS NOT NULL
          AND AgeGroup NOT IN (SELECT AgeGroup FROM gold.DimAgeGroup);


        -- 4. Ingestion into DimGeogrpahy(SCD Type 2 Pattern)

        -- STEP A: Close out old rows if the District or Region attributes changed
        UPDATE target 
        SET target.IsCurrent = 0, 
            target.ValidTo = GETDATE()
        FROM gold.DimGeography target
        INNER JOIN stage.Stg_Malaria_Permanent src 
            ON src.FacilityID = target.Source_FacilityID
        WHERE src.BatchID = @BatchID 
          AND target.IsCurrent = 1
          AND (target.DistrictName <> src.District OR target.RegionName <> src.Region);

        -- STEP B: Insert the new active rows (Handles both new facilities and changed history)
        INSERT INTO gold.DimGeography (Source_FacilityID, DistrictName, RegionName, IsCity, ValidFrom, IsCurrent)
        SELECT DISTINCT 
            src.FacilityID, 
            src.District, 
            src.Region,
            CASE WHEN src.District LIKE '%CITY%' THEN 1 ELSE 0 END,
            GETDATE(), 
            1
        FROM stage.Stg_Malaria_Permanent src
        WHERE src.BatchID = @BatchID 
          AND src.FacilityID IS NOT NULL 
          -- Only insert if the facility doesn't exist as active yet
          AND src.FacilityID NOT IN (
              SELECT Source_FacilityID 
              FROM gold.DimGeography 
              WHERE IsCurrent = 1
          );
        -- Commit everything safely if zero engine syntax alerts triggered
        COMMIT TRANSACTION;
                      --Audit Success (After a successful Commit)
                      UPDATE  audit.silver_to_gold_dimensions
                              SET EndTime = GETDATE(),
                              [status] = 'SUCCESS'
                    WHERE BatchID = @BatchID
                    AND [status] = 'RUNNING';
                               
            END TRY 
               BEGIN CATCH
                   IF @@TRANCOUNT <> 0
                   ROLLBACK TRANSACTION;
                   --Audit Failure(After any Violation detected during commit)
                   UPDATE audit.silver_to_gold_dimensions
                            SET [status] = 'FAILED',
                            TaskName     = 'Silver_To_Gold(dimensions)',
                            SourceTable  =  'Stage_Malaria_Permanent',
                            TargetTable  =   'Dimensional Tables',
                            EndTime      =  GETDATE(),
                            ErrorMessage = ERROR_MESSAGE()
                    WHERE BatchID = @BatchID 
                    AND [status] = 'RUNNING';
        THROW;
    END CATCH;
END;
