import Foundation
import SystemConfiguration

struct NetworkPreferences: Codable, Equatable {
    var mode: String = "system"
    var host: String?
    var port: Int?

    func validated() throws -> Self {
        if mode == "system" || mode == "direct" { return Self(mode: mode) }
        guard mode == "manual", let host, let port, (1...65535).contains(port) else {
            throw ReaderFailure("请选择代理模式并检查端口。")
        }
        let address = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !address.isEmpty, address.count <= 253,
              address.range(of: #"^[a-z0-9:.-]+$"#, options: .regularExpression) != nil,
              !address.contains(".."), !address.hasPrefix("."), !address.hasSuffix(".") else {
            throw ReaderFailure("代理地址只能填写 IP 地址或主机名。")
        }
        var ipv6 = in6_addr()
        var ipv4 = in_addr()
        if address.contains(":") {
            guard inet_pton(AF_INET6, address, &ipv6) == 1 else { throw ReaderFailure("IPv6 地址无效。") }
        } else if address.allSatisfy({ $0.isNumber || $0 == "." }) {
            guard inet_pton(AF_INET, address, &ipv4) == 1 else { throw ReaderFailure("IP 地址无效。") }
        } else if address.split(separator: ".").contains(where: {
            $0.count > 63 || $0.hasPrefix("-") || $0.hasSuffix("-")
        }) {
            throw ReaderFailure("主机名无效。")
        }
        return Self(mode: mode, host: address, port: port)
    }

    func environment(system: [String: Any]? = nil) throws -> [String: String] {
        let settings = try validated()
        var config: [String: Any] = [:]
        if settings.mode == "system" {
            config = system ?? (SCDynamicStoreCopyProxies(nil) as? [String: Any]) ?? [:]
        } else if let host = settings.host, let port = settings.port {
            for kind in ["HTTP", "HTTPS"] {
                config[kind + "Enable"] = 1
                config[kind + "Proxy"] = host
                config[kind + "Port"] = port
            }
        }
        func enabled(_ key: String) -> Bool { (config[key] as? NSNumber)?.boolValue == true }
        guard !enabled("ProxyAutoConfigEnable"), !enabled("ProxyAutoDiscoveryEnable") else {
            throw ReaderFailure("自动代理规则无法传递给本地服务，请使用手动代理。")
        }
        var result: [String: String] = [:]
        var bypass = ["localhost", "127.0.0.1", "::1"]
        for (kind, key, scheme) in [("HTTP", "HTTP_PROXY", "http"), ("HTTPS", "HTTPS_PROXY", "http"), ("SOCKS", "ALL_PROXY", "socks5")] where enabled(kind + "Enable") {
            guard !enabled("ExcludeSimpleHostnames"),
                  let address = config[kind + "Proxy"] as? String, let port = config[kind + "Port"] as? Int else {
                throw ReaderFailure("系统代理设置无法应用。")
            }
            let validated = try Self(mode: "manual", host: address, port: port).validated()
            let host = validated.host ?? ""
            let value = "\(scheme)://\(host.contains(":") ? "[\(host)]" : host):\(port)"
            result[key] = value
            result[key.lowercased()] = value
        }
        if !result.isEmpty {
            for entry in config["ExceptionsList"] as? [String] ?? [] {
                var host = entry.trimmingCharacters(in: .whitespacesAndNewlines)
                if host.hasPrefix("*.") { host.removeFirst() }
                if !host.isEmpty, host.range(of: #"[\s,*]"#, options: .regularExpression) == nil, !bypass.contains(host) {
                    bypass.append(host)
                }
            }
        }
        result["NO_PROXY"] = bypass.joined(separator: ",")
        result["no_proxy"] = result["NO_PROXY"]
        return result
    }
}
