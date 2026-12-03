xquery version "3.1";

(:
	FinTS/HBCI Setup-REST. Eigenes Modul, damit Demo/Initialize nicht an DI-Imports hängen.
:)

module namespace dmsetuphbci="http://exist-db.org/apps/restxq/docman-setup-hbci";

import module namespace user="http://bintellix.com/docman/user" at "/db/apps/docman/modules/module_user.xqm";
import module namespace hbci-setup="http://bintellix.com/docman/hbci-setup" at "/db/apps/docman/initialize/module_hbci_setup.xqy";

declare namespace rest="http://exquery.org/ns/restxq";
declare namespace output="http://www.w3.org/2010/xslt-xquery-serialization";
declare namespace http="http://expath.org/ns/http-client";

declare function local:require-dba() as empty-sequence() {
	if (user:isDba()) then ()
	else fn:error(QName("http://www.w3.org/2005/xqt-errors", "FOER0000"), "DBA required")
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

declare function local:error-response($code as xs:string, $description as xs:string) {
	let $local := if (contains($code, ":")) then substring-after($code, ":") else $code
	return
	(
		<rest:response>
			<http:response status="{if ($local = "Forbidden") then "403" else if ($local = "NotFound") then "404" else "400"}" message="{$description}"/>
		</rest:response>
		,
		<error code="{$code}">{$description}</error>
	)
};

declare
	%rest:GET
	%rest:path("/docman/xml/setup/hbci/module")
	%output:media-type("text/xml")
	%output:method("xml")
function dmsetuphbci:statusXML() {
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
function dmsetuphbci:statusJSON() {
	dmsetuphbci:statusXML()
};

declare
	%rest:POST
	%rest:path("/docman/xml/setup/hbci/module")
	%rest:query-param("resetPassports", "{$resetPassports}", "false")
	%output:media-type("text/xml")
	%output:method("xml")
function dmsetuphbci:installXML($resetPassports as xs:string*) {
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
function dmsetuphbci:installJSON($resetPassports as xs:string*) {
	dmsetuphbci:installXML($resetPassports)
};

declare
	%rest:DELETE
	%rest:path("/docman/xml/setup/hbci/module")
	%output:media-type("text/xml")
	%output:method("xml")
function dmsetuphbci:uninstallXML() {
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
function dmsetuphbci:uninstallJSON() {
	dmsetuphbci:uninstallXML()
};
