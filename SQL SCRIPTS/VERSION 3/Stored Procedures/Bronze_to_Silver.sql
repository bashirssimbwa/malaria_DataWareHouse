USE [MLanding1]
GO
/****** Object:  StoredProcedure [dbo].[SP_ELT_stage1_bronze_to_silver_staging]    Script Date: 2026/12/16 15:15:19 ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO

ALTER PROCEDURE [dbo].[SP_ELT_stage1_bronze_to_silver_staging]
--Input paramaters expected from the Master procedure/caller/parent SP
 @SourceTableName    NVARCHAR(100),
 @ReportingYear      INT,
 @BatchID            UNIQUEIDENTIFIER

AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

-- Declarations of Local Variables to be used inside The BEGIN..block
 
 DECLARE @Sql NVARCHAR(MAX);
 DECLARE @cross_apply_values NVARCHAR(MAX);
 DECLARE @RowsRead   INT;
 DECLARE @Rowswritten INT;


 -- Logging the start state 

INSERT INTO audit.bronze_to_silver(BatchID, TaskName, TargetTable, [Status], StartTime)
VALUES (@BatchID, 'Bronze_To_Silver', 'stage.Malaria_Permanent', 'RUNNING', GETDATE());

--  Transactional Work

BEGIN TRY
    BEGIN TRANSACTION;

        TRUNCATE TABLE stage.Stg_Malaria_Permanent;

 
                         --  Building  a dynamic column list from source table
 
                         SELECT @cross_apply_values = STRING_AGG( '(''' + COLUMN_NAME + ''', ' + CAST(QUOTENAME(COLUMN_NAME) AS NVARCHAR(MAX)) + ')' , ',')
                         FROM MLanding1.INFORMATION_SCHEMA.COLUMNS
                         WHERE TABLE_NAME = @SourceTableName
                           AND (COLUMN_NAME LIKE '%105-EP01c%' -- Confirmed Cases
                           OR COLUMN_NAME LIKE '%105-EP01d%'  -- Treated Cases
                             OR COLUMN_NAME LIKE '%105-MC04%' -- Pregnancy Cases 
                             OR COLUMN_NAME LIKE '%105-EP01b%'); -- TotalCases Recorded

                         -- 2. DynamicSQL  String generator
                         SET @Sql = '
                         WITH RawUnpivoted AS (
                             SELECT
                                 TRIM(organisationunitid) AS FacilityID,
                                 TRIM(orgunitlevel2) AS Region,
                                 TRIM(organisationunitname) AS District,
                                 ColName,
                                 TRY_CAST(Value AS INT) AS Value
                             FROM [MLanding1].bronze.' + QUOTENAME(@SourceTableName) + '

                            -- Using CROSS APPLY to retain Both null and Non-null values

                             CROSS APPLY (
                                 VALUES ' + @cross_apply_values + '
                             ) AS unpiv(ColName, [Value])
                         ),
                         AggregatedStaging AS (
                             SELECT 
                                 FacilityID, Region, District,
                                 ' + CAST(@ReportingYear AS VARCHAR(4)) + ' AS Year,
                                 CASE
                                     WHEN UPPER(ColName) LIKE ''%JANUARY%'' THEN 1
                                     WHEN UPPER(ColName) LIKE ''%FEBRUARY%'' THEN 2
                                     WHEN UPPER(ColName) LIKE ''%MARCH%'' THEN 3
                                     WHEN UPPER(ColName) LIKE ''%APRIL%'' THEN 4
                                     WHEN UPPER(ColName) LIKE ''%MAY%'' THEN 5
                                     WHEN UPPER(ColName) LIKE ''%JUNE%'' THEN 6
                                     WHEN UPPER(ColName) LIKE ''%JULY%'' THEN 7
                                     WHEN UPPER(ColName) LIKE ''%AUGUST%'' THEN 8
                                     WHEN UPPER(ColName) LIKE ''%SEPTEMBER%'' THEN 9
                                     WHEN UPPER(ColName) LIKE ''%OCTOBER%'' THEN 10
                                     WHEN UPPER(ColName) LIKE ''%NOVEMBER%'' THEN 11
                                     WHEN UPPER(ColName) LIKE ''%DECEMBER%'' THEN 12
                                 END AS Month,
                                 CASE 
                                     WHEN ColName LIKE ''105-EP01c%'' THEN ''ConfirmedCases''
                                     WHEN ColName LIKE ''105-EP01d%'' THEN ''TreatedCases''
                                     WHEN ColName LIKE ''105-MC04%'' THEN ''PregnancyCases''
                                     WHEN ColName LIKE ''105-EP01b%'' THEN ''TotalCasesRecorded''
                                 END AS CaseType,
                                 CASE
                                     WHEN UPPER(ColName) LIKE ''%0-28DYS%'' THEN ''0-28Dys''
                                     WHEN UPPER(ColName) LIKE ''%29DYS-4YRS%'' THEN ''29Days-4yrs''
                                     WHEN UPPER(ColName) LIKE ''%5-9YRS%'' THEN ''5-9yrs''
                                     WHEN UPPER(ColName) LIKE ''%10-19YRS%'' THEN ''10-19yrs''
                                     WHEN UPPER(ColName) LIKE ''%20+YRS%'' THEN ''20+''
                                     WHEN UPPER(ColName) LIKE ''%20-60YRS%'' THEN ''20-60Yrs'' 
                                 END AS AgeGroup,
                                 CASE 
                                     WHEN UPPER(ColName) LIKE ''%FEMALE%'' THEN ''Female''
                                     WHEN UPPER(ColName) LIKE ''%MALE%'' THEN ''Male''
                                 END AS Gender,
                                 Value
                             FROM RawUnpivoted
                         ),
                         PivotPayload AS (
                             SELECT 
                                 FacilityID, Region, District, Year, Month, AgeGroup, Gender,
                                 SUM(CASE WHEN CaseType = ''ConfirmedCases'' THEN Value END) AS ConfirmedCases,
                                 SUM(CASE WHEN CaseType = ''TreatedCases'' THEN Value END) AS TreatedCases,
                                 SUM(CASE WHEN CaseType = ''PregnancyCases'' THEN Value END) AS PregnancyCases,
                                 SUM(CASE WHEN CaseType = ''TotalCasesRecorded'' THEN Value END) AS TotalCasesRecorded
                             FROM AggregatedStaging
                             GROUP BY FacilityID, Region, District, Year, Month, AgeGroup, Gender
                         )
 
                         INSERT INTO [MLanding1].stage.Stg_Malaria_Permanent (
                             BatchID, FacilityID, Region, District, Year, Month, AgeGroup, Gender, 
                             ConfirmedCases, TreatedCases, PregnancyCases, TotalCasesRecorded
                         )
                         SELECT 
                             ''' + CAST(@BatchID AS VARCHAR(50)) + ''', FacilityID, Region, District, Year, Month, 
                             AgeGroup, Gender, ConfirmedCases, TreatedCases, PregnancyCases, TotalCasesRecorded
                         FROM PivotPayload;';

                EXEC sp_executesql @Sql;
                SET @RowsWritten = @@ROWCOUNT;

                                      
        COMMIT TRANSACTION;

                    -- Logging Success State
                UPDATE audit.bronze_to_silver
                SET [status]   = 'SUCCESS',
                    RowsRead   = @RowsRead,
                    RowsWritten = @RowsWritten,
                    EndTime     = SYSDATETIME()
                WHERE BatchID = @BatchID 
                      AND [status] = 'RUNNING';
        END TRY 
        BEGIN CATCH
               --- Reverting  the transaction incase of errors 
                IF XACT_STATE() <> 0
                    ROLLBACK TRANSACTION;
                SET @RowsWritten = 0;

                -- Logging failure state
                UPDATE audit.bronze_to_silver
                SET [Status] = 'FAILED',
                    RowsRead = @RowsRead,
                    RowsWritten = 0,
                    EndTime = SYSDATETIME(),
                    ErrorMessage = ERROR_MESSAGE()
                WHERE BatchID = @BatchID 
                    AND  [status] = 'RUNNING';

                THROW;
            END CATCH;
        END;
