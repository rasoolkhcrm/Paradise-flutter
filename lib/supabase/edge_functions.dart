// Edge Function calls from the app (R-017, D-029).
//
// The app never talks to the Supabase tables directly: RLS is
// enabled with no permissive policies, so the anon key cannot read
// or write them. Every server round-trip goes through an Edge
// Function, called with the anon key; the function validates the
// request and uses the service_role key Supabase injects into the
// function runtime (D-012). The service_role key never appears in
// this app.
//
// [invokeEdgeFunction] is the one call site. It throws on a
// non-200 status or a non-object response, so callers treat a throw
// as "not confirmed, stay queued / try later". Services take an
// optional [EdgeFunctionInvoker] so tests can fake the server
// without a Supabase connection.
library;

import 'dart:async';

import 'package:paradise/supabase/device_auth.dart';
import 'package:paradise/supabase/supabase_service.dart';

// FunctionException (and its FunctionsHttpException /
// FunctionsRelayException / FunctionsFetchException subclasses)
// come from functions_client via the supabase_flutter re-export:
// since functions_client 2.7 the client THROWS on every non-2xx
// status instead of returning it, so this is the only place the
// HTTP status of a failed Edge Function call can still be read.
import 'package:supabase_flutter/supabase_flutter.dart'
    show FunctionException, FunctionResponse;

/// Calls an Edge Function with a JSON body and returns its JSON
/// object response. Injectable so tests can fake the server.
typedef EdgeFunctionInvoker = Future<Map<String, dynamic>> Function(
  String name,
  Map<String, dynamic> body,
);

/// Thrown by [invokeEdgeFunction] when the call fails. The HTTP
/// [status] is kept (unlike a plain [Exception]) so callers can
/// tell a 401 device-proof rejection apart from a 500 server
/// error and report the real reason instead of a generic retry
/// message (R-267). Null when the call failed before any HTTP
/// response arrived. [body] is the parsed error response object
/// when the server sent one (F-05): the wipe function reports
/// its partial deleted counts, operation id, resume token and
/// wipe state there, so the caller can show the REAL state and
/// offer a resume instead of claiming nothing was deleted.
class EdgeFunctionException implements Exception {
  const EdgeFunctionException(this.message, {this.status, this.body});

  final String message;
  final int? status;
  final Map<String, dynamic>? body;

  @override
  String toString() => 'Edge Function returned status $status: $message';
}

/// The real invoker: calls the function through the Supabase client
/// (anon key) and returns the response object. The call is signed
/// with the device sync key (D-033, v2 protocol): the exact JSON
/// string is computed once and sent verbatim, so the server's HMAC
/// over the raw body matches, and the proof is bound to this
/// endpoint. When no key is stored yet (PIN never entered) the
/// call goes unsigned and the server answers 401. The wipe-data
/// call additionally carries the X-Wipe-Confirm header (F-01).
/// Throws [EdgeFunctionException] (with the HTTP status and the
/// response body) when the call fails, the status is not 200, or
/// the response is not an object.
Future<Map<String, dynamic>> invokeEdgeFunction(
  String name,
  Map<String, dynamic> body,
) async {
  final signed = await DeviceAuth().signedCall(
    body,
    functionName: name,
    includeWipeConfirm: name == 'wipe-data',
  );
  late final FunctionResponse response;
  try {
    // Explicit timeout (audit L7): every other network path in the
    // app is time-bounded; a hung invoke must not spin forever.
    response = await SupabaseService.instance.client.functions
        .invoke(
          name,
          body: signed.bodyJson,
          headers: signed.headers,
        )
        .timeout(const Duration(seconds: 30));
  } on FunctionException catch (e) {
    // F-34 live connection state: no HTTP response (status 0)
    // means the path is down; any response proves it works.
    if (e.status == 0) {
      SupabaseService.noteServerUnreachable();
    } else {
      SupabaseService.noteServerReachable();
    }
    // functions_client 2.7+ throws on every non-2xx status instead
    // of returning it (D-109): the HTTP status and the parsed error
    // body arrive here, on the exception. FunctionsFetchException
    // (no response at all) carries status 0 and is reported with a
    // null status, exactly like a plain network failure before.
    final details = e.details;
    throw EdgeFunctionException(
      'Edge Function $name returned status ${e.status}',
      status: e.status == 0 ? null : e.status,
      body: details is Map<String, dynamic> ? details : null,
    );
  } on TimeoutException {
    SupabaseService.noteServerUnreachable();
    throw EdgeFunctionException(
      'Edge Function $name timed out',
      status: null,
    );
  }
  SupabaseService.noteServerReachable();
  final data = response.data;
  if (response.status != 200) {
    throw EdgeFunctionException(
      'Edge Function $name returned status ${response.status}',
      status: response.status,
      body: data is Map<String, dynamic> ? data : null,
    );
  }
  if (data is! Map<String, dynamic>) {
    throw EdgeFunctionException(
      'Edge Function $name returned a non-object response',
      status: response.status,
    );
  }
  return data;
}
