// Single-file journal for the existing Flutter Web Smart Import workflow.
// Requires Dart JS interop; use the original conditional journal files for
// native Flutter builds. Keep the original key and JSON format so pending
// transactions from Phase 3F.6 remain recoverable after replacing this file.
// Stores transaction identifiers/revisions only, not source document bytes,
// credentials, or report values. Browser storage is local to this origin.

import 'dart:js_interop';
@JS('window.localStorage')
external _Storage get _storage;
extension type _Storage(JSObject _) implements JSObject {
  external JSString? getItem(JSString key);
  external void setItem(JSString key, JSString value);
  external void removeItem(JSString key);
}
class SmartImportJournal {
  static const supported = true;
  static String _key(String actor) => 'apex.smart_import.transaction.v1.$actor';
  static String? read(String actor) => _storage.getItem(_key(actor).toJS)?.toDart;
  static void save(String actor,String value) {
    final prior=read(actor);
    if(prior!=null&&prior!=value) throw StateError('A different transaction is already pending.');
    _storage.setItem(_key(actor).toJS,value.toJS);
    if(read(actor)!=value) throw StateError('Transaction recovery could not be saved.');
  }
  static void clear(String actor,String expected) {
    if(read(actor)==expected) _storage.removeItem(_key(actor).toJS);
  }
}
