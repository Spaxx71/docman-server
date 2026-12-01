(:
========================================================================
LICENSE AGREEMENT:
This software is distributed WITHOUT ANY WARRANTY and without even the
implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
========================================================================
This copy of Docman (a Document managgement an accounting system)
is licensed under the Server Side Public License (SSPL), v 1 ("the License").

See the License for details about distribution rights,
modification and transformation of it.

========================================================================
All rights reserved by bintellix GmbH, Germany
========================================================================
@Author: Eduard Huber
@Version: 1.0
========================================================================
:)

xquery version "3.1";

module namespace dmfiles="http://exist-db.org/apps/restxq/docman-files";

import module namespace main="http://bintellix.com/docman/main" at "/db/apps/docman/modules/module_main.xqm";
import module namespace tenant="http://bintellix.com/docman/tenant" at "/db/apps/docman/modules/module_tenant.xqm";
import module namespace files="http://bintellix.com/docman/files" at "/db/apps/docman/modules/module_files.xqm";

declare namespace rest="http://exquery.org/ns/restxq";
declare namespace output="http://www.w3.org/2010/xslt-xquery-serialization";
declare namespace http="http://expath.org/ns/http-client";

declare function local:paper-folder($tenant as xs:string, $folder as xs:string) as xs:boolean {
	$folder != ""
	and not($folder = ("transfer", "trash"))
	and not(matches($folder, "^[0-9]{4}$"))
	and xmldb:collection-available($main:home-data || "/" || $tenant || "/" || $folder)
};

(:
	GET /api/xml/tenants/{tenant}/files/{folder}
:)
declare
	%rest:GET
	%rest:path("/docman/xml/tenants/{$tenant}/files/{$folder}")
	%rest:query-param("user", "{$user}", "Guest")
	%output:media-type("text/xml")
	%output:method("xml")
function dmfiles:listXML($user as xs:string*, $tenant as xs:string, $folder as xs:string) {
	if (not(tenant:existsTenant($main:home-data, $tenant))) then
		(
			<rest:response>
				<http:response status="404" message="Invalid tenant"/>
			</rest:response>
			,
			<error>Invalid tenant id '{$tenant}'</error>
		)
	else if (not(local:paper-folder($tenant, $folder))) then
		(
			<rest:response>
				<http:response status="404" message="Invalid folder"/>
			</rest:response>
			,
			<error>Invalid company-paper folder '{$folder}'</error>
		)
	else
		files:index($main:home-data, $tenant, $folder)
};

declare
	%rest:GET
	%rest:path("/docman/json/tenants/{$tenant}/files/{$folder}")
	%rest:query-param("user", "{$user}", "Guest")
	%output:media-type("application/json")
	%output:method("json")
function dmfiles:listJSON($user as xs:string*, $tenant as xs:string, $folder as xs:string) {
	dmfiles:listXML($user, $tenant, $folder)
};

(:
	GET /api/xml/tenants/{tenant}/files/{folder}/{document}
:)
declare
	%rest:GET
	%rest:path("/docman/xml/tenants/{$tenant}/files/{$folder}/{$document}")
	%rest:query-param("user", "{$user}", "Guest")
	%output:method("binary")
function dmfiles:fileXML($user as xs:string*, $tenant as xs:string, $folder as xs:string, $document as xs:string) {
	if (not(tenant:existsTenant($main:home-data, $tenant)) or not(local:paper-folder($tenant, $folder))) then
		(
			<rest:response>
				<http:response status="404" message="Not found"/>
			</rest:response>
			,
			<error>Not found</error>
		)
	else
		let $filename := xs:anyURI($main:home-data || "/" || $tenant || "/" || $folder || "/" || $document)
		let $lower := lower-case(string($document))
		let $mime :=
			if (ends-with($lower, ".pdf")) then "application/pdf"
			else if (ends-with($lower, ".png")) then "image/png"
			else if (ends-with($lower, ".gif")) then "image/gif"
			else if (ends-with($lower, ".jpg") or ends-with($lower, ".jpeg")) then "image/jpeg"
			else if (ends-with($lower, ".tif") or ends-with($lower, ".tiff")) then "image/tiff"
			else xmldb:get-mime-type($filename)
		return
		(
			<rest:response xmlns:rest="http://exquery.org/ns/restxq">
				<output:serialization-parameters xmlns:output="http://www.w3.org/2010/xslt-xquery-serialization">
					<output:method value="binary"/>
					<output:media-type value="{$mime}"/>
				</output:serialization-parameters>
				<http:response status="200">
					<http:header name="Content-Type" value="{$mime}"/>
					<http:header name="Content-Disposition" value="inline"/>
				</http:response>
			</rest:response>
			,
			util:binary-doc($filename)
		)
};

declare
	%rest:GET
	%rest:path("/docman/json/tenants/{$tenant}/files/{$folder}/{$document}")
	%rest:query-param("user", "{$user}", "Guest")
	%output:method("binary")
function dmfiles:fileJSON($user as xs:string*, $tenant as xs:string, $folder as xs:string, $document as xs:string) {
	dmfiles:fileXML($user, $tenant, $folder, $document)
};
