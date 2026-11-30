xquery version "3.1";

(:
	Setup-REST unter /api/(xml|json)/setup/… und /initialize/docman
	Registrierung über initialize.xqy (Collection initialize/).
:)

module namespace dmsetup="http://exist-db.org/apps/restxq/docman-setup";

import module namespace main="http://bintellix.com/docman/main" at "/db/apps/docman/modules/module_main.xqm";
import module namespace user="http://bintellix.com/docman/user" at "/db/apps/docman/modules/module_user.xqm";
import module namespace di-setup="http://bintellix.com/docman/document-intelligence-setup" at "/db/apps/docman/initialize/module_document-intelligence_setup.xqy";
import module namespace hbci-setup="http://bintellix.com/docman/hbci-setup" at "/db/apps/docman/initialize/module_hbci_setup.xqy";
import module namespace demo-tenant="http://bintellix.com/docman/demo-tenant-setup" at "/db/apps/docman/initialize/module_demo-tenant_setup.xqm";

declare namespace rest="http://exquery.org/ns/restxq";
declare namespace output="http://www.w3.org/2010/xslt-xquery-serialization";
declare namespace http="http://expath.org/ns/http-client";

declare function local:require-dba() as empty-sequence() {
	if (user:isDba()) then ()
	else fn:error(QName('http://www.w3.org/2005/xqt-errors', 'FOER0000'), "DBA required")
};

declare function local:error-response($code as xs:string, $description as xs:string) {
	let $local := if (contains($code, ':')) then substring-after($code, ':') else $code
	return
	(
		<rest:response>
			<http:response status="{if ($local = 'Forbidden') then '403' else if ($local = 'NotFound') then '404' else '400'}" message="{$description}"/>
		</rest:response>
		,
		<error code="{$code}">{$description}</error>
	)
};

declare function local:ok($body as item()*) {
	(
		<rest:response>
			<http:response status="200"/>
		</rest:response>
		,
		$body
	)
};

declare function local:root() as xs:string { "/db/apps/docman" };

declare function local:year-param($year as xs:string*) as xs:integer {
	let $raw := normalize-space(string(($year[1], "")[1]))
	return
		if ($raw castable as xs:integer) then xs:integer($raw)
		else year-from-date(current-date())
};

(: ---------- Document Intelligence ---------- :)

declare
	%rest:GET
	%rest:path("/docman/xml/setup/document-intelligence")
	%output:media-type("text/xml")
	%output:method("xml")
function dmsetup:diStatusXML() {
	try {
		local:require-dba(),
		local:ok(di-setup:status(local:root()))
	} catch * {
		local:error-response(string($err:code), string($err:description))
	}
};

declare
	%rest:GET
	%rest:path("/docman/json/setup/document-intelligence")
	%output:media-type("application/json")
	%output:method("json")
function dmsetup:diStatusJSON() {
	dmsetup:diStatusXML()
};

declare
	%rest:POST
	%rest:path("/docman/xml/setup/document-intelligence")
	%output:media-type("text/xml")
	%output:method("xml")
function dmsetup:diInstallXML() {
	try {
		local:require-dba(),
		local:ok(di-setup:install(local:root()))
	} catch * {
		local:error-response(string($err:code), string($err:description))
	}
};

declare
	%rest:POST
	%rest:path("/docman/json/setup/document-intelligence")
	%output:media-type("application/json")
	%output:method("json")
function dmsetup:diInstallJSON() {
	dmsetup:diInstallXML()
};

declare
	%rest:DELETE
	%rest:path("/docman/xml/setup/document-intelligence")
	%output:media-type("text/xml")
	%output:method("xml")
function dmsetup:diUninstallXML() {
	try {
		local:require-dba(),
		local:ok(di-setup:uninstall(local:root()))
	} catch * {
		local:error-response(string($err:code), string($err:description))
	}
};

declare
	%rest:DELETE
	%rest:path("/docman/json/setup/document-intelligence")
	%output:media-type("application/json")
	%output:method("json")
function dmsetup:diUninstallJSON() {
	dmsetup:diUninstallXML()
};

declare
	%rest:GET
	%rest:path("/docman/xml/setup/document-intelligence/schedule")
	%output:media-type("text/xml")
	%output:method("xml")
function dmsetup:diScheduleStatusXML() {
	try {
		local:require-dba(),
		local:ok(<Schedule scheduled="{di-setup:job-scheduled()}"/>)
	} catch * {
		local:error-response(string($err:code), string($err:description))
	}
};

declare
	%rest:GET
	%rest:path("/docman/json/setup/document-intelligence/schedule")
	%output:media-type("application/json")
	%output:method("json")
function dmsetup:diScheduleStatusJSON() {
	dmsetup:diScheduleStatusXML()
};

declare
	%rest:POST
	%rest:path("/docman/xml/setup/document-intelligence/schedule")
	%output:media-type("text/xml")
	%output:method("xml")
function dmsetup:diScheduleStartXML() {
	try {
		local:require-dba(),
		let $ok := di-setup:schedule-start(local:root())
		return local:ok(<Schedule started="{$ok}"/>)
	} catch * {
		local:error-response(string($err:code), string($err:description))
	}
};

declare
	%rest:POST
	%rest:path("/docman/json/setup/document-intelligence/schedule")
	%output:media-type("application/json")
	%output:method("json")
function dmsetup:diScheduleStartJSON() {
	dmsetup:diScheduleStartXML()
};

declare
	%rest:DELETE
	%rest:path("/docman/xml/setup/document-intelligence/schedule")
	%output:media-type("text/xml")
	%output:method("xml")
function dmsetup:diScheduleStopXML() {
	try {
		local:require-dba(),
		local:ok(<Schedule stopped="{di-setup:schedule-stop()}"/>)
	} catch * {
		local:error-response(string($err:code), string($err:description))
	}
};

declare
	%rest:DELETE
	%rest:path("/docman/json/setup/document-intelligence/schedule")
	%output:media-type("application/json")
	%output:method("json")
function dmsetup:diScheduleStopJSON() {
	dmsetup:diScheduleStopXML()
};

(: ---------- HBCI / FinTS ---------- :)

declare
	%rest:GET
	%rest:path("/docman/xml/setup/hbci/module")
	%output:media-type("text/xml")
	%output:method("xml")
function dmsetup:hbciStatusXML() {
	try {
		local:require-dba(),
		local:ok(hbci-setup:status())
	} catch * {
		local:error-response(string($err:code), string($err:description))
	}
};

declare
	%rest:GET
	%rest:path("/docman/json/setup/hbci/module")
	%output:media-type("application/json")
	%output:method("json")
function dmsetup:hbciStatusJSON() {
	dmsetup:hbciStatusXML()
};

declare
	%rest:POST
	%rest:path("/docman/xml/setup/hbci/module")
	%rest:query-param("resetPassports", "{$resetPassports}", "false")
	%output:media-type("text/xml")
	%output:method("xml")
function dmsetup:hbciInstallXML($resetPassports as xs:string*) {
	try {
		local:require-dba(),
		local:ok(hbci-setup:install(($resetPassports[1], "false")[1] = "true"))
	} catch * {
		local:error-response(string($err:code), string($err:description))
	}
};

declare
	%rest:POST
	%rest:path("/docman/json/setup/hbci/module")
	%rest:query-param("resetPassports", "{$resetPassports}", "false")
	%output:media-type("application/json")
	%output:method("json")
function dmsetup:hbciInstallJSON($resetPassports as xs:string*) {
	dmsetup:hbciInstallXML($resetPassports)
};

declare
	%rest:DELETE
	%rest:path("/docman/xml/setup/hbci/module")
	%output:media-type("text/xml")
	%output:method("xml")
function dmsetup:hbciUninstallXML() {
	try {
		local:require-dba(),
		local:ok(hbci-setup:uninstall())
	} catch * {
		local:error-response(string($err:code), string($err:description))
	}
};

declare
	%rest:DELETE
	%rest:path("/docman/json/setup/hbci/module")
	%output:media-type("application/json")
	%output:method("json")
function dmsetup:hbciUninstallJSON() {
	dmsetup:hbciUninstallXML()
};

(: ---------- Demo tenant ---------- :)

declare
	%rest:POST
	%rest:path("/docman/xml/setup/demo")
	%rest:query-param("year", "{$year}", "")
	%output:media-type("text/xml")
	%output:method("xml")
function dmsetup:demoXML($year as xs:string*) {
	try {
		local:require-dba(),
		local:ok(demo-tenant:rebuild($main:home-data, local:year-param($year)))
	} catch * {
		local:error-response(string($err:code), string($err:description))
	}
};

declare
	%rest:POST
	%rest:path("/docman/json/setup/demo")
	%rest:query-param("year", "{$year}", "")
	%output:media-type("application/json")
	%output:method("json")
function dmsetup:demoJSON($year as xs:string*) {
	dmsetup:demoXML($year)
};

(: incremental seed — früheres test-seed :)
declare
	%rest:POST
	%rest:path("/docman/xml/tenants/{$tenant}/years/{$year}/test-seed")
	%output:media-type("text/xml")
	%output:method("xml")
function dmsetup:seedXML($tenant as xs:string, $year as xs:integer) {
	try {
		local:require-dba(),
		local:ok(demo-tenant:build($main:home-data, $tenant, $year))
	} catch * {
		local:error-response(string($err:code), string($err:description))
	}
};

(: ---------- Bootstrap initialize.xqy ---------- :)

declare
	%rest:POST
	%rest:path("/docman/xml/initialize/docman")
	%output:media-type("text/xml")
	%output:method("xml")
function dmsetup:initializeDocmanXML() {
	try {
		local:require-dba(),
		local:ok(util:eval(xs:anyURI("/db/apps/docman/initialize.xqy")))
	} catch * {
		local:error-response(string($err:code), string($err:description))
	}
};

declare
	%rest:POST
	%rest:path("/docman/json/initialize/docman")
	%output:media-type("application/json")
	%output:method("json")
function dmsetup:initializeDocmanJSON() {
	dmsetup:initializeDocmanXML()
};
