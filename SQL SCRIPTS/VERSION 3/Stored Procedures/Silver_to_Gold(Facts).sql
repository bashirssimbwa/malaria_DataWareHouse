USE [MLanding1]
GO
/****** Object:  StoredProcedure [dbo].[SP_ETL_Stage3_Silver_To_Gold_Fact]    Script Date: 2026/11/30 22:46:50 ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
ALTER PROCEDURE [dbo].[SP_ETL_Stage3_Silver_To_Gold_Fact]
     @BatchID UNIQUEIDENTIFIER,
     @RowsWritten INT OUTPUT

AS
BEGIN
            SET NOCOUNT ON;
    
            DECLARE @SumSourceCases BIGINT = 0, 
                    @SumSourceTreatedCases BIGINT = 0,
                    @SumSourcePregnancyCases BIGINT = 0,
                    @SumSourceConfirmedCases BIGINT = 0,
                    @SumTargetCases BIGINT = 0,
                    @SumTargetTreatedCases BIGINT = 0,
                    @SumTargetConfirmedCases BIGINT = 0,
                    @SumTargetPregnancyCases BIGINT = 0;
            DECLARE @StartTime DATETIME = GETDATE(); --Variable to capture starting time of the run
            DECLARE @BatchIDStr VARCHAR(50) = CAST(@BatchID AS VARCHAR(50));

     --Auditing  the start time and status of the run into the log table
     INSERT INTO audit.silver_to_gold_facts (BatchID, TaskName, SourceTable, TargetTable, Rowswritten, StartTime, [status] )
                  VALUES (@BatchID, 'Silver_To_Gold(Facts)', 'Stage_Malaria_Permanent', 'Fact_Malaria', 0, @StartTime, 'RUNNING');

      -- Creating  and inserting data into a Temp Table
      CREATE TABLE #SrcBatch(
                FacilityID VARCHAR(25),
                Year INT,
                Month INT,
                AgeKey INT,
                GenderKey INT,
                GeographyKey INT,
                ConfirmedCases INT,
                TreatedCases INT, 
                PregnancyCases INT,
                TotalCasesRecorded INT,
                DateKey INT
      );

      INSERT INTO #SrcBatch(
                Year, Month, AgeKey, GenderKey, GeographyKey,
                ConfirmedCases, TreatedCases, PregnancyCases, TotalCasesRecorded, DateKey
      )
      SELECT 
            d.Year, d.Month, age.AgeKey, g.GenderKey, geo.GeographyKey, stg.ConfirmedCases, stg.TreatedCases, stg.PregnancyCases,
            stg.TotalCasesRecorded, (d.Year * 10000 + d.Month * 100 + 1)
      FROM stage.Stg_Malaria_Permanent stg
           JOIN  gold.DimDate d ON (stg.Year * 10000 + stg.Month * 100 + 1) = d.DateKey
           JOIN gold.DimGeography geo ON stg.FacilityID = geo.Source_FacilityID AND geo.IsCurrent = 1
           JOIN gold.DimAgeGroup age ON stg.AgeGroup = age.AgeGroup
           JOIN gold.DimGender g ON g.Gender = stg.Gender
      WHERE  BatchID = @BatchID
      AND Region <> District;


      -- Indexing the Temp tale for faster Lookups 
      CREATE CLUSTERED INDEX IX_#SrcBatch_JoinKeys
            ON #SrcBatch (AgeKey, GenderKey, GeographyKey, DateKey);

     --Idempotency check
              IF EXISTS(
                        SELECT 1 FROM gold.Fact_Malaria f
                        JOIN #SrcBatch stg ON f.GeographyKey = stg.GeographyKey
                                            AND f.DateKey = stg.DateKey
                                            AND f.AgeKey = stg.AgeKey
                                            AND  f.GenderKey = stg.GenderKey
                    )
                    BEGIN 
                         SET @RowsWritten = 0;
                        -- Logging  a Duplicate Error Message
                        UPDATE audit.silver_to_gold_facts
                        SET TaskName = 'Duplicate_Batch_Check',     
                         Rowswritten =     0,
                          EndTime =      GETDATE(),
                          ErrorMessage =      'Duplicates detected',
                          [status] =     'FAILED'
                         WHERE BatchID = @BatchID
                         AND [status] = 'RUNNING'
                         AND TaskName = 'Silver_To_Gold(Facts)'
                         ;

                        RAISERROR('Duplicate records detected for BatchID %s. Batch Load aborted.', 
                              16, 1, @BatchIDStr);
                     RETURN;
                 END

            
            BEGIN TRANSACTION;
            BEGIN TRY

                -- 1. Data Ingestion into the Fact Table

                INSERT INTO gold.Fact_Malaria (
                    BatchID, 
                    GeographyKey,
                    DateKey, 
                    GenderKey, 
                    AgeKey, 
                    ConfirmedCases,
                    TreatedCases, 
                    PregnantCases, 
                    TotalCases,
                    LoadDate
                )
                SELECT
           	        @BatchID,
			        stg.GeographyKey,
			        stg.DateKey,
			        stg.GenderKey,
			        stg.AgeKey,
			        stg.ConfirmedCases,
			        stg.TreatedCases,
			        stg.PregnancyCases,
			        stg.TotalCasesRecorded,
			        GETDATE()
		        FROM #SrcBatch stg 
		             
		            
                SET @RowsWritten = @@ROWCOUNT;
  
                --  Running a  Balancing Check (QA Reconciliation), for Source Cases and Targetcases
        
                --Summing/Aggregating  Measures in the staging table
                SELECT @SumSourceCases = ISNULL(SUM(stg.TotalCasesRecorded), 0), 
                       @SumSourceTreatedCases = ISNULL(SUM(stg.TreatedCases), 0),
                       @SumSourcePregnancyCases = ISNULL(SUM(stg.PregnancyCases), 0),
                       @SumSourceConfirmedCases = ISNULL(SUM(stg.ConfirmedCases), 0)
                FROM #SrcBatch stg

            --Summing/Aggregating  Measures  recorded in the FactTable
            SELECT @SumTargetCases = ISNULL(SUM(TotalCases), 0),
                   @SumTargetTreatedCases = ISNULL(SUM(TreatedCases),0),
                   @SumTargetConfirmedCases = ISNULL(SUM(ConfirmedCases),0),
                   @SumTargetPregnancyCases = ISNULL(SUM(PregnantCases), 0)
            FROM gold.Fact_Malaria 
            WHERE BatchID = @BatchID;

                -- Comparing Source Cases and Target Cases  Before Commit
                IF (@SumSourceCases = @SumTargetCases) 
                    AND (@SumSourceTreatedCases = @SumTargetTreatedCases)
                    AND (@SumSourceConfirmedCases = @SumTargetConfirmedCases)
                    AND (@SumSourcePregnancyCases = @SumTargetPregnancyCases)

               BEGIN 
                -- Commit everything incase  of  zero syntax alerts triggered/detected
                            COMMIT TRANSACTION;
                     -- Audit SUCCESS (after a successful Commmit)
                       UPDATE  audit.silver_to_gold_facts
                               SET [status] = 'SUCCESS',
                                   EndTime = GETDATE(),
                                   Rowswritten = @RowsWritten
                              WHERE BatchID = @BatchID
                              AND  [status] = 'RUNNING'
                               AND TaskName = 'Silver_To_Gold(Facts)';
                END 
                   ELSE 
                       BEGIN 

                             RAISERROR('Reconciliation failed: Source data aggregates  do not match fact table inserts.', 16, 1);
                       END
              
    END TRY

        BEGIN CATCH
                    IF @@TRANCOUNT <> 0
                    ROLLBACK TRANSACTION;
                    SET @RowsWritten = 0;
                    UPDATE audit.silver_to_gold_facts
                    SET [status] = 'FAILED',
                       TaskName = 'Silver_To_Gold(Facts)',
                       SourceTable = 'Stage_Malaria_Permanent',
                       TargetTable = 'Fact_Malaria',
                       Rowswritten = @RowsWritten,
                       EndTime     = GETDATE(),
                       ErrorMessage = ERROR_MESSAGE()
                    WHERE BatchID  = @BatchID
                    AND [status] = 'RUNNING'
                    AND TaskName = 'Silver_To_Gold(Facts)';

            THROW;
      END CATCH;         
END;
