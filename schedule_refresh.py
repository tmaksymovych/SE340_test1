import os
import time
import psycopg2

DB_HOST = os.getenv("DB_HOST", "localhost")
DB_NAME = os.getenv("DB_NAME", "postgres")
DB_USER = os.getenv("DB_USER", "postgres")
DB_PASS = os.getenv("DB_PASS", "lucy1809")



REFRESH_INTERVAL = int(os.getenv("REFRESH_INTERVAL", "30"))

def refresh_materialized_view():
    try:
        
        conn = psycopg2.connect(
            host="localhost",
            database="postgres",
            user="postgres",
            password="lucy1809"
        )

        conn.autocommit = True
        
        cur = conn.cursor()
        print(f"[{time.strftime('%Y-%m-%d %H:%M:%S')}] Starting background refresh...")
        
       
        cur.execute("REFRESH MATERIALIZED VIEW mv_daily_fraud_summary;")
        
        print(f"[{time.strftime('%Y-%m-%d %H:%M:%S')}] Success! View is up to date.")
        
        cur.close()
        conn.close()
    except Exception as e:
        print(f"[{time.strftime('%Y-%m-%d %H:%M:%S')}] Error occurred: {e}")

if __name__ == "__main__":
    print("Background Fraud Analytics Scheduler initialized.")
    while True:
        refresh_materialized_view()
        time.sleep(REFRESH_INTERVAL)