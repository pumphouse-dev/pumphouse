FROM alpine:3.25
RUN apk add --no-cache squid=7.8-r0 openssl \
  && mkdir -p /etc/squid/tls \
  && openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj /CN=unused \
       -keyout /etc/squid/tls/unused.pem -out /tmp/cert.pem \
  && cat /tmp/cert.pem >> /etc/squid/tls/unused.pem \
  && chown -R squid:squid /etc/squid/tls
COPY squid.conf approved_hosts /etc/squid/
COPY has_sni.sh /usr/local/bin/has_sni.sh
RUN chmod 755 /usr/local/bin/has_sni.sh && squid -k parse -f /etc/squid/squid.conf
USER squid
CMD ["squid", "-N", "-d", "1", "-f", "/etc/squid/squid.conf"]
