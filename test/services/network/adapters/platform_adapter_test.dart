import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/network/adapters/platform_adapter.dart';
import 'package:fluxdo/services/network/adapters/webview_http_adapter.dart';
import 'package:fluxdo/services/network/flux_request_spec.dart';

void main() {
  RequestOptions options(
    String path, {
    String method = 'GET',
    String baseUrl = 'https://qingju.me',
    ResponseType? responseType,
    Map<String, dynamic>? headers,
    Map<String, dynamic>? extra,
  }) {
    return RequestOptions(
      path: path,
      baseUrl: baseUrl,
      method: method,
      responseType: responseType,
      headers: headers,
      extra: extra,
    );
  }

  group('requestCanUseWebViewAdapter', () {
    test('主站 JSON API 可以由 WebView 接管', () {
      expect(requestCanUseWebViewAdapter(options('/latest.json')), isTrue);
    });

    test('主站写操作可以由 WebView 接管', () {
      expect(
        requestCanUseWebViewAdapter(options('/posts', method: 'POST')),
        isTrue,
      );
    });

    test('MessageBus、子域和二进制请求不进入兼容提示', () {
      expect(
        requestCanUseWebViewAdapter(options('/message-bus/abc/poll')),
        isFalse,
      );
      expect(
        requestCanUseWebViewAdapter(
          options('/api/v1/user', baseUrl: 'https://cdn.qingju.me'),
        ),
        isFalse,
      );
      expect(
        requestCanUseWebViewAdapter(
          options('/download.json', responseType: ResponseType.bytes),
        ),
        isFalse,
      );
    });

    test('明确 HTML 请求默认不进入兼容提示，显式标注的主站 HTML 可由 WebView 接管', () {
      expect(
        requestCanUseWebViewAdapter(
          options('/', headers: {'Accept': 'text/html'}),
        ),
        isFalse,
      );
      expect(
        requestCanUseWebViewAdapter(
          options(
            '/',
            headers: {'Accept': 'text/html'},
            extra: {
              WebViewHttpAdapter.resourceKindExtraKey:
                  WebViewHttpAdapter.resourceKindHtml,
            },
          ),
        ),
        isTrue,
      );
      expect(
        requestCanUseWebViewAdapter(
          options(
            '/',
            headers: {'Accept': 'text/html'},
            extra: {
              WebViewHttpAdapter.resourceKindExtraKey:
                  WebViewHttpAdapter.resourceKindHtml,
              FluxRequestKeys.skipWebViewAdapter: true,
            },
          ),
        ),
        isFalse,
      );
      expect(
        requestCanUseWebViewAdapter(
          options(
            '/',
            baseUrl: 'https://cdn.qingju.me',
            headers: {'Accept': 'text/html'},
            extra: {
              WebViewHttpAdapter.resourceKindExtraKey:
                  WebViewHttpAdapter.resourceKindHtml,
            },
          ),
        ),
        isFalse,
      );
    });
  });

  group('WebView 适配器补充边界', () {
    test('stream 响应不交给 WebView 适配器', () {
      expect(
        requestCanUseWebViewAdapter(
          options('/download.json', responseType: ResponseType.stream),
        ),
        isFalse,
      );
    });

    test('显式 skipWebViewAdapter 旁路普通主站 API', () {
      expect(
        requestCanUseWebViewAdapter(
          options(
            '/latest.json',
            extra: {FluxRequestKeys.skipWebViewAdapter: true},
          ),
        ),
        isFalse,
      );
    });

    test('CF 端点必须走原生栈，即使路径形似 JSON API', () {
      expect(
        requestCanUseWebViewAdapter(
          options(
            '/cdn-cgi/challenge-platform/h/b/flow/ov1/abc.json',
            headers: {'X-Requested-With': 'XMLHttpRequest'},
          ),
        ),
        isFalse,
      );
    });

    test('普通页面 GET 不进入兼容提示，XHR 标注的同一路径可以由 WebView 接管', () {
      expect(requestCanUseWebViewAdapter(options('/some/page')), isFalse);
      expect(
        requestCanUseWebViewAdapter(
          options(
            '/some/page',
            headers: {'X-Requested-With': 'XMLHttpRequest'},
          ),
        ),
        isTrue,
      );
    });

    test('显式图片资源仅允许同源 GET/HEAD 的二进制响应', () {
      final imageExtra = {
        WebViewHttpAdapter.resourceKindExtraKey:
            WebViewHttpAdapter.resourceKindImage,
      };
      expect(
        requestCanUseWebViewAdapter(
          options(
            '/uploads/photo.webp',
            responseType: ResponseType.bytes,
            extra: imageExtra,
          ),
        ),
        isTrue,
      );
      expect(
        requestCanUseWebViewAdapter(
          options(
            '/uploads/photo.webp',
            method: 'HEAD',
            responseType: ResponseType.bytes,
            extra: imageExtra,
          ),
        ),
        isTrue,
      );
      expect(
        requestCanUseWebViewAdapter(
          options(
            '/uploads/photo.webp',
            method: 'POST',
            responseType: ResponseType.bytes,
            extra: imageExtra,
          ),
        ),
        isFalse,
      );
      expect(
        requestCanUseWebViewAdapter(
          options('/uploads/photo.webp', extra: imageExtra),
        ),
        isFalse,
      );
      expect(
        requestCanUseWebViewAdapter(
          options(
            '/uploads/photo.webp',
            baseUrl: 'https://cdn.qingju.me',
            responseType: ResponseType.bytes,
            extra: imageExtra,
          ),
        ),
        isFalse,
      );
    });

    test('主站写方法按当前支持集合判定，OPTIONS 不接管', () {
      for (final method in ['PUT', 'PATCH', 'DELETE']) {
        expect(
          requestCanUseWebViewAdapter(options('/posts/1', method: method)),
          isTrue,
          reason: method,
        );
      }
      expect(
        requestCanUseWebViewAdapter(options('/posts/1', method: 'OPTIONS')),
        isFalse,
      );
    });
  });
}
