// 浏览器搜索引擎设置（第 207 条第二轮从 WebBrowserTool.swift 原样搬来）。

import Foundation
import UIKit
import WebKit

// MARK: - 搜索引擎（第 186 条，11-14）

/// 用户在设置 → 浏览器里选的搜索引擎（11-14 用户："能不能加入一个设置 模型可以选择搜索引擎 反正safari可以选择"）。
/// AI 用 open_web_page 的 search 只给关键词，App 按这里拼结果页网址；默认必应。网址 11-14 逐个打开核对过。
enum BrowserSearchEngine: String, Codable, CaseIterable, Identifiable, Sendable {
    case bing
    case baidu
    case google
    case sogou
    case so360
    case duckDuckGo

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bing: return "必应"
        case .baidu: return "百度"
        case .google: return "谷歌"
        case .sogou: return "搜狗"
        case .so360: return "360 搜索"
        case .duckDuckGo: return "DuckDuckGo"
        }
    }

    /// 结果页网址：关键词按网址规则转义。DuckDuckGo 用不靠脚本的轻量版，读起来干净。
    func resultsURL(for query: String) -> URL? {
        var components: URLComponents?
        switch self {
        case .bing: components = URLComponents(string: "https://www.bing.com/search")
        case .baidu: components = URLComponents(string: "https://www.baidu.com/s")
        case .google: components = URLComponents(string: "https://www.google.com/search")
        case .sogou: components = URLComponents(string: "https://www.sogou.com/web")
        case .so360: components = URLComponents(string: "https://www.so.com/s")
        case .duckDuckGo: components = URLComponents(string: "https://html.duckduckgo.com/html/")
        }
        let name: String
        switch self {
        case .baidu: name = "wd"
        case .sogou: name = "query"
        default: name = "q"
        }
        components?.queryItems = [URLQueryItem(name: name, value: query)]
        return components?.url
    }
}
