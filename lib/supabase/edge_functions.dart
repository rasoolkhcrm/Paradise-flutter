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

import 'package:paradise/supabase/device_auth.dart';
import 'package:paradise/supabase/supabase_service.dart';

/// Calls an Edge Function with a JSON body and returns its JSON
/// object response. Injectable so tests can fake the server.
typedef EdgeFunctionInvoker =
    Future<Map<String, dynamic>> Function(
      String name,
      Map<String, dynamic> body,
    );

/// The real invoker: calls the function through the Supabase client
/// (anon key) and returns the response object. The call is signed
/// with the device sync key (D-033): the exact JSON string is
/// computed once and sent verbatim, so the server's HMAC over the
/// raw body matches. When no key is stored yet (PIN never entered)
/// the call goes unsigned and the server answers 401. Throws when
/// the call fails, the status is not 200, or the response is not
/// an object.
Future<Map<String, dynamic>> invokeEdgeFunction(
  String name,
  Map<String, dynamic> body,
) async {
  final signed = await DeviceAuth().signedCall(body);
  final response = await SupabaseService.instance.client.functions.invoke(
    name,
    body: signed.bodyJson,
    headers: signed.headers,
  );
  if (response.status != 200) {
    throw Exception(
      'Edge Function $name returned status ${response.status}',
    );
  }
  final data = response.data;
  if (data is! Map<String, dynamic>) {
    throw Exception('Edge Function $name returned a non-object response');
  }
  return data;
}
