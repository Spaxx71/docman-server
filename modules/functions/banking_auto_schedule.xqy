xquery version "3.1";

(:
Schedule or refresh the FinTS auto-update job.
Call: /exist/rest/db/apps/docman/modules/functions/banking_auto_schedule.xqy

Der Job läuft stündlich; banking_auto_update_process.xqy führt Updates
nur gegen 06:00 Uhr aus und respektiert pro Konto
OnlineBanking/Parameters/Parameter[@name='updateIntervalHours'] (@enabled, Wert in Stunden, Default 24).
:)

import module namespace scheduler="http://exist-db.org/xquery/scheduler";

let $root := '/db/apps/docman'
let $job-uri := $root || '/modules/functions/banking_auto_update_process.xqy'
let $name := 'docman-fints-auto-update'
(: hourly — actual run gated to ~06:00 in the process script :)
let $period := 60 * 60 * 1000
let $drop :=
	try { scheduler:delete-scheduled-job($name) } catch * { () }
let $ok :=
	scheduler:schedule-xquery-periodic-job(
		$job-uri,
		$period,
		$name,
		<parameters/>,
		60000,
		-1,
		false()
	)
return
	<result job="{$name}" scheduled="{$ok}" period-ms="{$period}" target-hour="6" script="{$job-uri}"/>
