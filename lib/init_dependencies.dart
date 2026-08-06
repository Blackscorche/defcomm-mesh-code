import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:get_storage/get_storage.dart';

final EdgezMeshSession meshSession = EdgezMeshSession();
final GetStorage storage = GetStorage();
final EdgezIdentityStore identityStore = EdgezIdentityStore();

T serviceLocator<T>() {
  if (T == EdgezMeshSession) return meshSession as T;
  if (T == GetStorage) return storage as T;
  if (T == EdgezIdentityStore) return identityStore as T;
  throw StateError('No service registered for $T');
}
