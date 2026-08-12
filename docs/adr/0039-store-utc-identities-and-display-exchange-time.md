# Store UTC identities and display exchange time

Bar identity and trace timestamps use UTC epoch values, while charts render exchange-local time by default with an explicit IANA timezone and may show device-local time secondarily. Exports carry both the UTC value and timezone name and never store unzoned wall time, preserving machine identity without making traders mentally translate market sessions.
