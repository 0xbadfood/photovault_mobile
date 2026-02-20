import 'dart:collection';

class TransmitItem {
  TransmitItem({
    required this.fileId,
    required this.path,
    required this.uploadName,
    required this.fileSize,
    required this.offset,
    required this.chunkSize,
    this.retryCount = 0,
  });

  final int fileId;
  final String path;
  final String uploadName;
  final int fileSize;
  int offset;
  final int chunkSize;
  int retryCount;
}

class TransmitQueue {
  final Queue<TransmitItem> _items = Queue<TransmitItem>();

  bool get isEmpty => _items.isEmpty;
  bool get isNotEmpty => _items.isNotEmpty;
  int get length => _items.length;

  void clear() => _items.clear();

  void add(TransmitItem item) => _items.addLast(item);

  TransmitItem? peek() => _items.isEmpty ? null : _items.first;

  TransmitItem? removeFirst() => _items.isEmpty ? null : _items.removeFirst();
}
