xquery version "3.0";

import module namespace config="http://www.tei-c.org/tei-simple/config" at "modules/config.xqm";

declare variable $exist:path external;
declare variable $exist:resource external;
declare variable $exist:controller external;
declare variable $exist:prefix external;
declare variable $exist:root external;

declare variable $allowOrigin := local:allowOriginDynamic(request:get-header("Origin"));

declare function local:allowOriginDynamic($origin as xs:string?) {
    let $origin := replace($origin, "^(\w+://[^/]+).*$", "$1")
    return
        if (local:checkOriginWhitelist($config:origin-whitelist, $origin)) then
            $origin
        else
            "*"
};

declare function local:checkOriginWhitelist($regexes, $origin) {
    if (empty($regexes)) then
        false()
    else if (matches($origin, head($regexes))) then
        true()
    else
        local:checkOriginWhitelist(tail($regexes), $origin)
};

(:~
 : True if the request path or a query parameter contains a ".." path segment.
 : Many endpoints build database paths from request input, so such requests are
 : rejected up front to prevent access outside the intended collections.
 : Only the query string is inspected: reading parameters via request:get-parameter
 : would consume form-encoded request bodies before they reach the API.
 :)
declare function local:has-parent-segment() as xs:boolean {
    let $decode := function($str as xs:string) {
        try { xmldb:decode($str) } catch * { $str }
    }
    return
        matches($decode($exist:path), "(^|/)\.\.(/|$)") or
        (some $param in tokenize(request:get-query-string(), "&amp;")
            satisfies matches($decode(substring-after($param, "=")), "(^|/)\.\.(/|$)"))
};

(:~
 : True if the query string has a parameter that makes eXist's REST server run a query
 : or return source code. Every forward below reaches the REST server, a forward to an
 : XQuery included, so such a request must be answered here. Names are decoded as the
 : servlet decodes them (%5Fquery is _query). Only the query string is read: reading
 : parameters via request:get-parameter would consume form-encoded request bodies.
 :)
declare function local:has-rest-param() as xs:boolean {
    some $param in tokenize(request:get-query-string(), "&amp;")
    satisfies (
        let $name := substring-before($param || "=", "=")
        return try { xmldb:decode($name) } catch * { $name }
    ) = ("_query", "_xpath", "_xsl", "_source")
};

(:~
 : Requests forwarded to a stored resource are limited to these methods: eXist's REST
 : server runs a query posted to a resource as form data or as an XML query document.
 : Other methods go to the API router.
 :)
declare variable $local:resource-methods := ("GET", "HEAD", "OPTIONS");

if (local:has-rest-param()) then (
    response:set-status-code(400),
    <error>Invalid request: REST server parameters are not allowed</error>
)

else if (local:has-parent-segment()) then (
    response:set-status-code(400),
    <error>Invalid request: path segments '..' are not allowed</error>
)

else if ($exist:path eq '') then
    <dispatch xmlns="http://exist.sourceforge.net/NS/exist">
        <redirect url="{request:get-uri()}/"/>
    </dispatch>

else if ($exist:path eq "/") then
    (: forward root path to index.xql :)
    <dispatch xmlns="http://exist.sourceforge.net/NS/exist">
        <redirect url="index.html"/>
    </dispatch>

(: static HTML page for API documentation should be served directly to make sure it is always accessible :)
else if ($exist:path eq '/api.html' and request:get-method() = $local:resource-methods) then
    <dispatch xmlns="http://exist.sourceforge.net/NS/exist">
        <forward url="{$exist:controller}/templates/api.html"/>
    </dispatch>

(: static resources from the resources, transform, templates, odd or modules subirectories are directly returned :)
else if ((matches($exist:path, "^.*/(resources|transform|templates)/.*$")
    or matches($exist:path, "^.*/odd/.*\.css$")
    or matches($exist:path, "^.*/modules/.*\.json$"))
    and request:get-method() = $local:resource-methods) then
    let $dir := replace($exist:path, "^.*/(resources|transform|modules|templates|odd)/.*$", "$1")
    return
        <dispatch xmlns="http://exist.sourceforge.net/NS/exist">
            <forward url="{$exist:controller}/{$dir}/{substring-after($exist:path, '/' || $dir || '/')}">
            {
                if ($dir = "transform") then
                    <set-header name="Cache-Control" value="no-cache"/>
                else if (contains($exist:path, "/resources/fonts/")) then
                    <set-header name="Cache-Control" value="max-age=31536000"/>
                else 
                    (),
                <set-header name="Access-Control-Allow-Origin" value="{$allowOrigin}"/>,
                if ($allowOrigin = "*") then () else <set-header name="Access-Control-Allow-Credentials" value="true"/>
            }
            </forward>
        </dispatch>

(: other images are resolved against the data collection and also returned directly :)
else if (matches($exist:resource, "\.(png|jpg|jpeg|gif|tif|tiff|txt|mei)$", "s")
    and request:get-method() = $local:resource-methods) then
    <dispatch xmlns="http://exist.sourceforge.net/NS/exist">
        <forward url="{$exist:controller}/data/{$exist:path}">
            <set-header name="Cache-Control" value="max-age=31536000"/>
        </forward>
    </dispatch>

(: all other requests are passed on the Open API router :)
else
    let $main := 
        if (matches($exist:path, "^/+api/+(?:odd|lint)")) then 
            "api-odd.xql" 
        (: only LaTeX and app generation may run with dba privileges :)
        else if (matches($exist:path, "^/+api/+document/+.+/+tex$") or matches($exist:path, "^/+api/+apps/+generate$")) then
            "api-dba.xql"
        else 
            "api.xql"
    return
        <dispatch xmlns="http://exist.sourceforge.net/NS/exist">
            <forward url="{$exist:controller}/modules/lib/{$main}">
                <set-header name="Access-Control-Allow-Origin" value="{$allowOrigin}"/>
                { if ($allowOrigin = "*") then () else <set-header name="Access-Control-Allow-Credentials" value="true"/> }
                <set-header name="Access-Control-Allow-Methods" value="GET, POST, DELETE, PUT, PATCH, OPTIONS"/>
                <set-header name="Access-Control-Allow-Headers" value="Content-Type, api_key, Authorization"/>
                <set-header name="Access-Control-Expose-Headers" value="pb-start, pb-total"/>
            </forward>
        </dispatch>
