FROM alpine:3.25
RUN apk add --no-cache squid=7.8-r0 openssl \
  && mkdir -p /etc/squid/tls /etc/squid/approved \
  && openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj /CN=unused \
       -keyout /etc/squid/tls/unused.pem -out /tmp/cert.pem \
  && cat /tmp/cert.pem >> /etc/squid/tls/unused.pem \
  && chown -R squid:squid /etc/squid/tls
COPY images/proxy/squid.conf /etc/squid/
COPY images/proxy/has_sni.sh /usr/local/bin/
# The cluster mounts the real list of approved hosts over this one.
RUN chmod 755 /usr/local/bin/has_sni.sh && echo example.com > /etc/squid/approved/approved_hosts && squid -k parse -f /etc/squid/squid.conf
USER squid
CMD ["squid", "-N", "-d", "1", "-f", "/etc/squid/squid.conf"]
